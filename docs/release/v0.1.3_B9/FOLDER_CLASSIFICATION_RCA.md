# 폴더가 든 모음에서 세부 분류가 되지 않던 원인 (v0.1.3 B9)

## 증상
모음 '…'(최상위 23개 = 낱개 파일 21 + 폴더 2, 폴더 안 104·17개): 세부 분류 화면에 후보가 없고, 보관 계획은 "이동 0 · 남음 23", 보관 버튼 "0개".

## 원인(코드로 확인)
1. **후보에서 폴더를 통째로 뺐다.** `ArchiveAutoReviewRunner.subgroupSuggestions`(B8 `ArchiveAutoReviewRunner.swift:165–166`)가 `!isDirectory`로 폴더 레코드를 제외했다. 폴더는 레코드 하나라 안의 121개는 어디에서도 후보가 되지 못했다.
2. **분류가 보관에 묶여 있었다.** 후보 조건이 `lifecycle == .archived && primary == 이 모음`(163·166행)이고, 계획은 모음에 보관 폴더가 없으면 막혔다(`ArchiveSubgroups.swift` `plan` 첫 guard). 적용은 항상 하위 폴더로 옮기는 것(`ArchiveSubgroupExecutor.execute`)뿐이었다.
3. **열거 결과가 분류로 가지 않았다.** `ArchiveTree`·`ArchiveFolderBrowser`는 측정·지문·화면 표시에만 쓰였다.
4. **진입 버튼이 Auto-Review 요약에 묶여 있었다.** `CollectionReviewPanel`은 `review.summary`가 있을 때만 "세부 분류"를 보였다.

B8은 2를 의도적으로 둔 것이다("폴더는 통째로 두며 안의 파일을 나누지 않습니다"). 틀린 것은 "나누려면 옮겨야 한다"는 전제였다 — 옮기지 않는 소속(논리 분류)이 없었다.

## 수정
- 폴더 안 파일을 (폴더 레코드 ID, 상대 경로)로 가리키는 중첩 항목으로 읽어 캐시한다(`ArchiveNestedAnalyzer`).
- 후보 = 아직 세부 모음에 들지 않은 낱개 파일 + 중첩 항목. 보관 여부는 조건이 아니다(`ArchiveCollectionClassifier.analysis`).
- 기본 적용은 소속만 만드는 논리 분류(`ArchiveClassificationExecutor.apply(mode: .logical)`).
- 버튼은 항상 보인다.

## 확인
`SmartArchiveNestedClassificationTests.reportedScenario` — 파일 21 + 폴더 104·17을 합성해 분석 → 추천 → 일부 적용 → 경로 불변 → 재적용 무변화 → 되돌리기. `archivedFolderStillClassifies` — 보관 계획 이동 0인 상태에서 분류 적용.

실제 사용자 모음에서는 실행하지 않았다(지시서 §2-11). 실제 DB는 사본에 v8 스키마만 적용해 확인했다(`DATA_INTEGRITY_REPORT.md`).
