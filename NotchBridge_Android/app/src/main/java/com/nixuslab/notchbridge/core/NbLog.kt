package com.nixuslab.notchbridge.core

/**
 * core 계층은 android.util.Log를 쓰지 않는다(JVM 테스트에서 예외). 앱은 시작 시 [NbLog.sink]를 교체한다.
 * 비밀(키·비밀번호·토큰)은 절대 로그에 남기지 않는다. 지문은 공개 값이라 로그에 남겨도 된다.
 */
interface NbLogger {
    fun d(tag: String, msg: String)
    fun i(tag: String, msg: String)
    fun w(tag: String, msg: String, t: Throwable? = null)
    fun e(tag: String, msg: String, t: Throwable? = null)
}

object StdoutLogger : NbLogger {
    override fun d(tag: String, msg: String) = println("D/$tag: $msg")
    override fun i(tag: String, msg: String) = println("I/$tag: $msg")
    override fun w(tag: String, msg: String, t: Throwable?) = println("W/$tag: $msg${t?.let { " ($it)" } ?: ""}")
    override fun e(tag: String, msg: String, t: Throwable?) = println("E/$tag: $msg${t?.let { " ($it)" } ?: ""}")
}

object NbLog {
    const val TAG_SERVER = "NB.Server"
    const val TAG_CLIENT = "NB.Client"
    const val TAG_DISCOVERY = "NB.Discovery"
    const val TAG_RECEIVE = "NB.Receive"
    const val TAG_SEND = "NB.Send"
    const val TAG_APP = "NB.App"

    @Volatile
    var sink: NbLogger = StdoutLogger

    fun d(tag: String, msg: String) = sink.d(tag, msg)
    fun i(tag: String, msg: String) = sink.i(tag, msg)
    fun w(tag: String, msg: String, t: Throwable? = null) = sink.w(tag, msg, t)
    fun e(tag: String, msg: String, t: Throwable? = null) = sink.e(tag, msg, t)
}
