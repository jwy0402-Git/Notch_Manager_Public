#!/bin/zsh
# Finder에서 더블클릭해 실행하는 파일 — macOS는 .command를 터미널에서 실행한다.
# (.sh는 이 Mac에서 기본 앱이 Xcode로 지정돼 있어 더블클릭하면 실행되지 않고 코드가 열린다.)
#
# 동작: ./make_app.sh --run
#   빌드 → 실행 중인 앱 정상 종료 → 이전 앱을 Notch_Management/_backups/에 보존 → 교체 → 실행
#   (설치 잠금·설치 기록 _backups/install-log.tsv). dist/ 게시 패키지는 만들지 않는다(Notch_Management/make_app.sh).
cd "${0:A:h}" || exit 1
./make_app.sh --run
code=$?
print ""
if (( code == 0 )); then
  print "완료 — 새로 빌드한 앱을 설치하고 실행했습니다."
else
  print "실패(종료 코드 $code) — 위 메시지를 확인하세요. 설치된 앱은 바뀌지 않았습니다(빌드 실패 시 기존 앱을 다시 실행)."
fi
if [[ -t 0 ]]; then read -k 1 "?아무 키나 누르면 이 창을 닫습니다…"; print ""; fi
exit $code
