-- 함께 찍은 파일을 묶어 보이는 묶음 번호. RAW와 JPEG를 함께 찍으면 두 파일이 각각 사진 한 장으로 기록되고 같은 번호를 가진다.
-- 비어 있으면 혼자인 사진이다. 묶음은 보이는 방식일 뿐이라 휴지통, 되살리기, 비우기는 지금처럼 한 장씩 동작한다.
-- 하나를 비워도 다른 하나는 남고, 되살리면 번호가 그대로라 다시 묶여 보인다.
--
-- 번호는 앱이 정한다. 같은 번호의 사진은 출처(source, source_asset_id)가 같아야 기록된다(src/routes/photos.ts).
-- 사진 앱의 RAW와 JPEG는 같은 사진(PHAsset)의 두 파일이라 출처가 같다. 번호가 겹쳐도 다른 사진이 끼어들지 않는다.
--
-- 이 번호(0008)에는 원래 RAW를 사진 줄의 칸으로 두는 마이그레이션이 있었다. 배포 전에 소유자 허락으로 이 방식으로 바꿨다.
ALTER TABLE photos ADD COLUMN bundle_id TEXT;

CREATE INDEX photos_bundle_id ON photos (bundle_id) WHERE bundle_id IS NOT NULL;
