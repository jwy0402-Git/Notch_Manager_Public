package com.nixuslab.notchbridge.workspace

import android.content.Context
import android.content.Intent
import android.media.MediaCodecList
import android.media.MediaFormat
import android.os.Build
import android.os.Bundle
import android.view.MotionEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.BackHandler
import androidx.activity.compose.setContent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import com.nixuslab.notchbridge.NotchBridgeApp
import com.nixuslab.notchbridge.core.display.DisplayOffer
import com.nixuslab.notchbridge.core.display.DisplayRequest
import com.nixuslab.notchbridge.ui.glass.NbButton
import com.nixuslab.notchbridge.ui.glass.NbButtonKind
import com.nixuslab.notchbridge.ui.theme.Nb
import com.nixuslab.notchbridge.ui.theme.NbTheme
import kotlinx.coroutines.delay

/**
 * 유선 확장 화면(v0.1.4 B1) — 화면 전체가 Mac·PC의 모니터다.
 * 시스템 막대를 숨기고 화면을 켜 둔다. 터치·펜은 호스트로 보낸다. 위쪽 가운데의 작은 손잡이를 누르면 메뉴(끝내기)가 나온다.
 * 다른 앱으로 나가면 화면 받기를 멈추지만 호스트의 디스플레이는 잠시 남는다 — 돌아오면 창 배치 그대로 이어진다.
 */
class DisplayActivity : ComponentActivity() {
    private val workspace get() = NotchBridgeApp.graph.workspace
    /** 사용자가 "끝내기"를 눌렀다 — 호스트의 디스플레이까지 없앤다. */
    private var userEnded = false
    /** 화면을 보낼 Windows PC(지문). 없으면 케이블로 이어진 호스트(Mac). */
    private val pc: String? get() = intent?.getStringExtra(EXTRA_PC)
    /** 같은 네트워크로 화면을 보낼 Mac(지문) — v0.1.4 B2. 그 Mac에 케이블로도 이어져 있으면 케이블로 간다. */
    private val host: String? get() = intent?.getStringExtra(EXTRA_HOST)
    /** "extend" · "mirror" — 없으면 호스트가 정한다. */
    private val mode: String? get() = intent?.getStringExtra(EXTRA_MODE)

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT >= 28) window.attributes = window.attributes.apply { layoutInDisplayCutoutMode = WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES }
        WindowInsetsControllerCompat(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.systemBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        setContent {
            NbTheme {
                DisplayScreen(workspace, onRetry = { workspace.startDisplay(request(), pc, host) }, onEnd = { userEnded = true; finish() },
                    onTethering = if (pc != null) ({ openTethering() }) else null)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        workspace.startDisplay(request(), pc, host)
    }

    override fun onStop() {
        super.onStop()
        workspace.stopDisplay(keepHostDisplay = !userEnded)
    }

    /** USB 테더링 설정을 연다 — 케이블로 이은 PC와 케이블 위의 네트워크로 이어진다(앱이 대신 켤 수는 없다). */
    private fun openTethering() {
        val direct = Intent().setClassName("com.android.settings", "com.android.settings.TetherSettings").addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        runCatching { startActivity(direct) }.onFailure {
            runCatching { startActivity(Intent(android.provider.Settings.ACTION_WIRELESS_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
        }
    }

    /** 이 화면의 실제 픽셀(가로로 눕힌 값)·주사율·밀도와 풀 수 있는 코덱. */
    private fun request(): DisplayRequest {
        val (w, h) = if (Build.VERSION.SDK_INT >= 30) {
            windowManager.maximumWindowMetrics.bounds.let { it.width() to it.height() }
        } else {
            val size = android.graphics.Point()
            @Suppress("DEPRECATION") windowManager.defaultDisplay.getRealSize(size)
            size.x to size.y
        }
        @Suppress("DEPRECATION")
        val refresh = (if (Build.VERSION.SDK_INT >= 30) display?.refreshRate else windowManager.defaultDisplay.refreshRate) ?: 60f
        return DisplayRequest(maxOf(w, h), minOf(w, h), refresh.toDouble(), resources.displayMetrics.densityDpi, decodableCodecs(), mode)
    }

    private fun decodableCodecs(): List<String> {
        val list = MediaCodecList(MediaCodecList.REGULAR_CODECS)
        fun can(mime: String) = list.findDecoderForFormat(MediaFormat.createVideoFormat(mime, 1920, 1080)) != null
        return buildList {
            if (can("video/hevc")) add(DisplayOffer.CODEC_HEVC)
            if (can("video/avc")) add(DisplayOffer.CODEC_H264)
        }
    }

    companion object {
        const val EXTRA_PC = "pc"
        const val EXTRA_HOST = "host"
        const val EXTRA_MODE = "mode"

        /** [pc]: 화면을 보낼 Windows PC의 지문. [host]: 같은 네트워크의 Mac 지문. 둘 다 없으면 케이블로 이어진 호스트. [mode]: "extend" · "mirror". */
        fun start(context: Context, pc: String? = null, host: String? = null, mode: String? = null) {
            context.startActivity(Intent(context, DisplayActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .putExtra(EXTRA_PC, pc).putExtra(EXTRA_HOST, host).putExtra(EXTRA_MODE, mode))
        }
    }
}

@Composable
private fun DisplayScreen(workspace: WorkspaceController, onRetry: () -> Unit, onEnd: () -> Unit, onTethering: (() -> Unit)? = null) {
    val state by workspace.display.collectAsState()
    var menu by remember { mutableStateOf(false) }
    BackHandler { menu = !menu }
    Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        val offer = (state as? WorkspaceController.DisplayState.Streaming)?.offer
        val scale = offer?.scale ?: 1
        // 호스트 화면의 비율대로 그린다(PC 모니터를 비출 때는 태블릿과 비율이 다르다) — 남는 자리는 검게 둔다. 터치도 그 안에서만 잡는다.
        AndroidView(
            modifier = if (offer != null && offer.height > 0) Modifier.aspectRatio(offer.width.toFloat() / offer.height) else Modifier.fillMaxSize(),
            factory = { context ->
                SurfaceView(context).apply {
                    holder.addCallback(object : SurfaceHolder.Callback {
                        override fun surfaceCreated(holder: SurfaceHolder) = workspace.setSurface(holder.surface)
                        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit
                        override fun surfaceDestroyed(holder: SurfaceHolder) = workspace.setSurface(null)
                    })
                    val touch = DisplayTouchMapper { workspace.sendInput(it) }
                    setOnTouchListener { view, event -> touch.onTouch(event, view.width, view.height); true }
                    setOnGenericMotionListener { view, event -> touch.onGeneric(event, view.width, view.height) }
                    setOnHoverListener { view, event -> touch.onGeneric(event, view.width, view.height) }
                    tag = touch
                }
            },
            update = { view -> (view.tag as? DisplayTouchMapper)?.scale = scale },
        )
        when (val s = state) {
            is WorkspaceController.DisplayState.Streaming -> Unit
            is WorkspaceController.DisplayState.Connecting -> Notice(s.message)
            is WorkspaceController.DisplayState.WaitingForAccess ->
                Notice("${s.hostAlias}에서 \"허용\"을 눌러 주세요.\n${s.hostAlias}의 NotchBridge 기기 목록에 요청이 표시됩니다.")
            is WorkspaceController.DisplayState.Failed -> Notice(s.message) {
                Row(horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
                    NbButton("다시 시도", onClick = onRetry)
                    // PC: 케이블로 이었다면 USB 테더링을 켜야 PC가 이 기기에 닿는다.
                    onTethering?.let { NbButton("USB 테더링 설정", onClick = it, kind = NbButtonKind.Secondary) }
                    NbButton("닫기", onClick = onEnd, kind = NbButtonKind.Secondary)
                }
            }
            WorkspaceController.DisplayState.Idle -> Notice("확장 화면을 시작하는 중…")
        }
        // 손잡이: 화면을 가리지 않게 작고 흐리게. 누르면 메뉴.
        Box(
            Modifier.align(Alignment.TopCenter).padding(top = 6.dp).width(56.dp).height(18.dp)
                .clip(RoundedCornerShape(9.dp)).background(Color.White.copy(alpha = if (menu) 0.5f else 0.14f))
                .clickable { menu = !menu }.semantics { contentDescription = "확장 화면 메뉴" },
        )
        if (menu) {
            DisplayMenu(state, workspace, onDismiss = { menu = false }, onEnd = onEnd, modifier = Modifier.align(Alignment.TopCenter).padding(top = 32.dp))
        }
    }
}

@Composable
private fun Notice(text: String, actions: @Composable (() -> Unit)? = null) {
    Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
        Column(Modifier.widthIn(max = 520.dp).padding(Nb.spacing.xl), horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Nb.spacing.lg)) {
            Text(text, color = Color.White, textAlign = TextAlign.Center)
            actions?.invoke()
        }
    }
}

@Composable
private fun DisplayMenu(state: WorkspaceController.DisplayState, workspace: WorkspaceController, onDismiss: () -> Unit, onEnd: () -> Unit, modifier: Modifier) {
    // 1초마다 그린 프레임 수를 읽어 초당 프레임을 보인다(메뉴가 열려 있을 때만).
    var fps by remember { mutableStateOf(0) }
    LaunchedEffect(Unit) {
        var last = workspace.counters().first
        while (true) {
            delay(1_000)
            val now = workspace.counters().first
            fps = (now - last).coerceAtLeast(0); last = now
        }
    }
    Column(
        modifier.clip(RoundedCornerShape(16.dp)).background(Color(0xE6101418)).padding(Nb.spacing.lg),
        horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(Nb.spacing.md),
    ) {
        val line = when (state) {
            is WorkspaceController.DisplayState.Streaming ->
                "${state.hostAlias} ${if (state.offer.extended == false || state.offer.mode == DisplayRequest.MODE_MIRROR) "화면 복제" else "확장 화면"} · ${state.offer.width}×${state.offer.height} · ${fps}fps"
            else -> "확장 화면"
        }
        Text(line, color = Color.White)
        Row(horizontalArrangement = Arrangement.spacedBy(Nb.spacing.sm)) {
            NbButton("계속", onClick = onDismiss, kind = NbButtonKind.Secondary)
            NbButton("화면 끝내기", onClick = onEnd)
        }
    }
}

/**
 * 터치·펜·마우스를 화면 흐름의 입력으로 바꾼다(v0.1.4 B1).
 * 한 손가락·펜 = 누르고 끌기, 두 손가락 끌기 = 휠, 펜 옆 버튼·마우스 오른쪽 = 보조 버튼, 떠 있는 펜 = 포인터 이동.
 */
class DisplayTouchMapper(private val send: (com.nixuslab.notchbridge.core.display.DisplayInput) -> Unit) {
    var scale = 1
        set(value) { if (field != value) { field = value; scroll = com.nixuslab.notchbridge.core.display.TwoFingerScroll(value.coerceAtLeast(1)) } }
    private var scroll = com.nixuslab.notchbridge.core.display.TwoFingerScroll(1)
    /** 두 번째 손가락이 닿았다 — 모든 손가락이 떨어질 때까지 끌기로 돌아가지 않는다. */
    private var scrolling = false

    private fun tool(e: MotionEvent) = when (e.getToolType(0)) {
        MotionEvent.TOOL_TYPE_STYLUS -> com.nixuslab.notchbridge.core.display.DisplayInput.TOOL_STYLUS
        MotionEvent.TOOL_TYPE_ERASER -> com.nixuslab.notchbridge.core.display.DisplayInput.TOOL_ERASER
        MotionEvent.TOOL_TYPE_MOUSE -> com.nixuslab.notchbridge.core.display.DisplayInput.TOOL_MOUSE
        else -> com.nixuslab.notchbridge.core.display.DisplayInput.TOOL_FINGER
    }

    private fun buttons(e: MotionEvent, pressed: Boolean): Int {
        val secondary = e.buttonState and (MotionEvent.BUTTON_STYLUS_PRIMARY or MotionEvent.BUTTON_SECONDARY) != 0
        return (if (pressed) 1 else 0) or (if (secondary) 2 else 0)
    }

    private fun emit(action: Int, e: MotionEvent, w: Int, h: Int, x: Float = e.x, y: Float = e.y, pressed: Boolean = false, dx: Int = 0, dy: Int = 0) {
        val I = com.nixuslab.notchbridge.core.display.DisplayInput
        send(com.nixuslab.notchbridge.core.display.DisplayInput(action, tool(e), 0, buttons(e, pressed), I.normalize(x, w), I.normalize(y, h),
            if (pressed) (e.pressure.coerceIn(0f, 1f) * 65535f).toInt() else 0, dx, dy))
    }

    private fun center(e: MotionEvent): Pair<Float, Float> = (e.getX(0) + e.getX(1)) / 2f to (e.getY(0) + e.getY(1)) / 2f

    fun onTouch(e: MotionEvent, w: Int, h: Int) {
        val I = com.nixuslab.notchbridge.core.display.DisplayInput
        when (e.actionMasked) {
            MotionEvent.ACTION_DOWN -> { scrolling = false; emit(I.DOWN, e, w, h, pressed = true) }
            MotionEvent.ACTION_POINTER_DOWN -> if (e.pointerCount == 2 && !scrolling) {
                // 끌기를 취소하고 휠로 바꾼다.
                emit(I.CANCEL, e, w, h, x = e.getX(0), y = e.getY(0))
                scrolling = true
                center(e).let { scroll.begin(it.first, it.second) }
            }
            MotionEvent.ACTION_MOVE -> if (scrolling) {
                if (e.pointerCount >= 2) {
                    val (cx, cy) = center(e)
                    scroll.move(cx, cy)?.let { (dx, dy) -> emit(I.SCROLL, e, w, h, x = cx, y = cy, dx = dx, dy = dy) }
                }
            } else {
                emit(I.MOVE, e, w, h, pressed = true)
            }
            MotionEvent.ACTION_POINTER_UP -> if (scrolling) scroll.end()
            MotionEvent.ACTION_UP -> { if (!scrolling) emit(I.UP, e, w, h); scrolling = false }
            MotionEvent.ACTION_CANCEL -> { if (!scrolling) emit(I.CANCEL, e, w, h); scrolling = false; scroll.end() }
        }
    }

    /** 떠 있는 펜·마우스의 이동과 휠. */
    fun onGeneric(e: MotionEvent, w: Int, h: Int): Boolean {
        val I = com.nixuslab.notchbridge.core.display.DisplayInput
        return when (e.actionMasked) {
            MotionEvent.ACTION_HOVER_MOVE, MotionEvent.ACTION_HOVER_ENTER -> { emit(I.HOVER, e, w, h); true }
            MotionEvent.ACTION_SCROLL -> {
                // 마우스 휠 한 칸 = 호스트 40점.
                val dx = (e.getAxisValue(MotionEvent.AXIS_HSCROLL) * 40f).toInt()
                val dy = (e.getAxisValue(MotionEvent.AXIS_VSCROLL) * 40f).toInt()
                if (dx != 0 || dy != 0) emit(I.SCROLL, e, w, h, dx = dx, dy = dy)
                true
            }
            else -> false
        }
    }
}
