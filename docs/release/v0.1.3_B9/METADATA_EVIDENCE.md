# 메타데이터와 근거

- 추출기는 기존 `ArchiveMetadataExtractor.extract` 그대로(새 라이브러리 없음).
- 촬영일 우선순위(기존 계약 유지): EXIF `DateTimeOriginal`+`OffsetTimeOriginal` > EXIF(시간대 없음) > QuickTime `creationDate` > 파일명 패턴 > 알 수 없음.
- **파일 수정일·폴더 이름은 촬영일로 쓰지 않는다.** 지시서 §6.2의 5·6순위(폴더명·수정 시각)는 기존 계약("수정일로 대신하지 않는다")과 충돌해 넣지 않았다 — 잘못된 날짜로 묶는 것보다 "날짜 확인 불가"가 안전하다. 폴더 구조는 날짜가 아니라 "받은 폴더별" 방법의 근거로 쓴다.
- 근거 표시(파일마다): 메타데이터 확인(`exif+offset`·`exif`·`quicktime`) · 파일명에서 추출(`filename`) · 날짜 확인 불가(`unknown`). 확률 수치는 만들지 않는다.
- 종류: 확장자 기준 `ArchiveFileKind`(사진·동영상·문서·압축·오디오·기타). 추출기는 UTType으로 이미지·영상을 가린다. 내용 기반 판별(매직 바이트)은 하지 않는다 — "파일 종류별" 근거 문구에 "확장자 기준"이라고 적었다.
- 추출 실패는 제외가 아니다: 날짜 없는 영상·문서도 후보로 남고 폴더·종류·이름 방법에 참여한다.

시험: `realExtractorReadsExif`(합성 JPEG의 EXIF), `missingMetadata`(내용이 영상·PDF가 아닌 파일).
