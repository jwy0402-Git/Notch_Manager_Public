# Windows 받은 파일 위치 (감사 2.6·2.7·2.8)

- **원인(2.6)**: 받은 파일 카드가 "경로가 있는 첫 파일"을 저장 위치로 썼다(`transfers_page.rs:77-79`). 폴더를 받을 때 엔진은 파일마다 최종 경로만 적고 폴더 루트는 적지 않는다(`receive.rs::commit_folder`).
- **수리**: 화면 모델에 `saved_root`를 더했다 — 파일의 최종 경로에서 "루트를 포함한 상대 경로"의 루트 아래 부분만큼 뒤에서 떼어 낸다. 받는 쪽이 이름을 "Root (1)"로 바꿨어도 실제 폴더를 가리킨다. 엔진 기록 형식은 바꾸지 않았다(이전 기록도 그대로 계산된다).
- **없는 파일(2.8)**: `activity::presence`가 5초마다 위치를 다시 본다. 없으면 카드를 흐리게 하고 이유를 말하며 "탐색기에서 보기"를 끈다. 왜 없는지는 추측하지 않는다.
- **시각(2.7)**: 실제 시각(이 PC의 시간대) + 상대 시각, 끝난 기록은 날짜 묶음.

시험: `a_received_folder_points_at_its_root_not_at_its_first_file`, `presence_tells_missing_from_present_without_guessing_why`, `times_show_both_relative_and_actual_and_group_by_day` — PASS.
