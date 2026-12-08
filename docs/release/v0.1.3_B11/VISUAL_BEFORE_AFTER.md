# 화면 Before / After (v0.1.3 B11)

## 정직한 상태

**After 스크린샷은 없다.** 이 Mac에서는 Windows 창과 Galaxy 화면을 실제로 띄워 찍을 수 없었다(Windows는 실기·러너, Android는 기기 연결 또는 에뮬레이터 세션이 필요). 화면은 다음으로만 확인했다.

| 플랫폼 | Before 근거 | After 확인 수단 |
|---|---|---|
| Windows | 감사 원본의 서술(`qa/v0.1.3_B11/WINDOWS_UIUX_AUDIT_B10.txt` — 스크린샷 파일은 받지 않았다) | 머리 없는 화면 시험: 모든 화면 × 너비 4종 × 테마 3종을 그려 글자·잘림·명령을 확인(27개) |
| Android | `Screenshot_20261123_040504.png`(Build 6, 저장소에 넣지 않음) | 컴파일 + 순수 규칙 시험. 화면을 본 사람은 없다 |
| Mac | — | 컴파일 + 규칙 시험. 텍스트 창을 띄워 보지 않았다 |

## 글로 적는 Before → After

**Windows 활동 줄**
```
Before(기록):  [ ] 받음  테스트 MacBook Pro
               폴더 Windows_NotchBridge · 파일 2개 · 11.1 MB
               ● 완료   11.1 MB / 11.1 MB · 파일 2개   같은 네트워크 · PC가 가져감   20시간 전
               [자세히] [기록 삭제…]
After(활동):   [ ] [↓]  Windows_NotchBridge
                        테스트 MacBook Pro에서 받음  [폴더]  파일 2개 · 11.1 MB  2026-11-22 08:05 (20시간 전)
                        C:\…\NotchBridge\Windows_NotchBridge (1)
               ✓ 완료   [같은 네트워크]
               [탐색기에서 보기] [자세히] [더 보기 ▾]
```

**Android 신뢰 기기(Build 6 → B8 이후)**
```
Before:  테스트 MacBook Pro 신   폴더 보내기
                                   뢰
                                   함   신뢰 해제
         Mac17,6 · 172.30.1.97:53317 · 마지막 04:05
After:   테스트 MacBook Pro                  ⋮
         Mac17,6
         (신뢰함) (연결됨)
```

실기에서 화면을 확인하면 이 문서에 스크린샷을 더한다.
