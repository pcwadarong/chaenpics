#!/usr/bin/env bash
# D1(폴더, 태그, 메모 같은 사진 정보)을 SQL 파일로 남기고 R2의 사진을 맥의 외장 디스크로 복사한다.
# 둘 다 성공했을 때만 서버에 백업한 때를 남긴다.
# 서버는 마지막 기록 뒤 30일이 지나면 백업 알림을 보낸다(api/src/jobs/notify.ts).
#
# R2에서는 읽기만 한다. rclone copy는 디스크에 없거나 달라진 파일만 받아 오고, R2와 디스크 어느 쪽의 파일도 없애지 않는다.
# 키가 그 파일의 내용 해시인 곳(원본, 라이브 포토 영상)은 --immutable로 받는다. 디스크에 이미 있는 파일을 고쳐 쓰지 않고,
# R2의 같은 이름 파일과 내용이 다르면 오류로 멈춘다. 같은 이름이면 내용도 같아야 하니, 다르면 디스크의 좋은 백업본을 지키고 사람이 본다.
# 썸네일은 키가 썸네일이 아니라 원본의 해시다. 휴지통을 비운 뒤 같은 원본을 다시 올리면 바이트가 다른 썸네일이 같은 키에 들어가서,
# --immutable을 붙이면 그 뒤 백업이 매번 실패한다. 썸네일은 원본에서 다시 만들 수 있어 덮어써도 된다.
# sync를 쓰지 않는 건 R2에서 없어진 파일을 디스크에서도 없애기 때문이다. 코드 실수로 R2에서 사라진 사진이 백업에서도 사라진다.
#
# 쓰는 법은 api/README.md의 "백업"에 있다. 실제 버킷 이름, 경로, 주소는 레포에 적지 않고 환경 변수로 받는다.
#   CHAENPICS_BACKUP_SOURCE  rclone이 읽을 곳. "<remote 이름>:<버킷 이름>" 꼴이다
#   CHAENPICS_BACKUP_DEST    복사해 둘 디스크의 폴더. 미리 만들어 둔다
#   CHAENPICS_API_URL        백업한 때를 남길 서버 주소. --dry-run이면 쓰지 않는다
#   CHAENPICS_BACKUP_TOKEN   배포한 서버의 BACKUP_TOKEN(docs/APPLE.md 7번). 로컬 서버에는 없어도 된다
#   CHAENPICS_D1_TOKEN, CHAENPICS_D1_ACCOUNT_ID, CHAENPICS_D1_DATABASE_ID
#                            D1을 읽을 읽기 전용 토큰과 그 D1의 자리. api/backup/exportD1.ts가 쓴다
set -euo pipefail

usage() {
  echo "사용법: scripts/backup.sh [--dry-run]" >&2
  echo "  --dry-run  D1을 읽을 수 있는지와 받아 올 사진을 보여주기만 하고, 파일도 기록도 만들지 않아요" >&2
}

dry_run=false
case "$#:${1:-}" in
  0:) ;;
  1:--dry-run) dry_run=true ;;
  *) usage; exit 2 ;;
esac

missing=()
[[ -n "${CHAENPICS_BACKUP_SOURCE:-}" ]] || missing+=(CHAENPICS_BACKUP_SOURCE)
[[ -n "${CHAENPICS_BACKUP_DEST:-}" ]] || missing+=(CHAENPICS_BACKUP_DEST)
[[ "$dry_run" == true || -n "${CHAENPICS_API_URL:-}" ]] || missing+=(CHAENPICS_API_URL)
for name in CHAENPICS_D1_TOKEN CHAENPICS_D1_ACCOUNT_ID CHAENPICS_D1_DATABASE_ID; do
  [[ -n "${!name:-}" ]] || missing+=("$name")
done
if ((${#missing[@]} > 0)); then
  echo "환경 변수를 채워 주세요: ${missing[*]}" >&2
  exit 2
fi

# 외장 디스크가 빠져 있으면 /Volumes 아래(윈도우는 D:/ 같은 드라이브)의 경로가 없다. 그대로 복사하면 rclone이 내장 디스크에 같은 이름의 폴더를 만들어 채운다.
if [[ ! -d "$CHAENPICS_BACKUP_DEST" ]]; then
  echo "복사해 둘 폴더가 없어요: $CHAENPICS_BACKUP_DEST" >&2
  echo "외장 디스크가 연결됐는지 확인하고, 처음이면 폴더를 먼저 만들어 주세요." >&2
  exit 1
fi

if ! command -v rclone >/dev/null; then
  echo "rclone이 없어요. 맥은 brew install rclone, 윈도우는 winget install Rclone.Rclone으로 설치해 주세요(docs/BACKUP-WINDOWS.md)." >&2
  exit 1
fi

if ! command -v node >/dev/null; then
  echo "node가 없어요. api/package.json의 engines에 맞는 Node를 설치해 주세요." >&2
  exit 1
fi

# D1을 사진보다 먼저 남긴다. 사진은 휴지통 비우기 말고는 R2에서 없어지지 않아서, 먼저 읽은 D1에 있는 사진은 뒤이은 복사로 디스크에 온다.
# 반대 순서면 복사하는 사이에 올린 사진이 D1에만 있고 디스크에는 없다.
# D1이 실패해도 사진 복사는 한다. 사진은 다시 만들 수 없어서 사진 정보 때문에 미루지 않는다. 다만 백업 전체는 실패로 끝낸다.
exporter="$(cd "$(dirname "${BASH_SOURCE[0]}")/../api/backup" && pwd)/exportD1.ts"
d1_saved=true
if [[ "$dry_run" == true ]]; then
  node "$exporter" --dry-run || d1_saved=false
else
  node "$exporter" --out-dir "${CHAENPICS_BACKUP_DEST%/}/d1" || d1_saved=false
fi

# 버킷의 맨 위 폴더. api/src/storage.ts가 키를 만드는 곳과 같아야 한다. 새 폴더가 생기면 여기에 더한다(test/backupScript.test.ts가 확인한다).
# meta/environment(버킷의 환경 이름, api/src/env.ts의 ENVIRONMENT_KEY)는 사진이 아니고 환경마다 달라서 받지 않는다.
content_hash_prefixes=(originals live)
replaceable_prefixes=(thumbs)

dry_run_flag=()
[[ "$dry_run" == true ]] && dry_run_flag=(--dry-run)

copy_prefix() {
  local prefix="$1"
  shift
  rclone copy "$@" ${dry_run_flag[@]+"${dry_run_flag[@]}"} \
    "${CHAENPICS_BACKUP_SOURCE%/}/$prefix" "${CHAENPICS_BACKUP_DEST%/}/$prefix"
}

copied=true
for prefix in "${content_hash_prefixes[@]}"; do
  copy_prefix "$prefix" --immutable || { copied=false; break; }
done
if [[ "$copied" == true ]]; then
  for prefix in "${replaceable_prefixes[@]}"; do
    copy_prefix "$prefix" || { copied=false; break; }
  done
fi

if [[ "$dry_run" == true ]]; then
  [[ "$copied" == true && "$d1_saved" == true ]] || exit 1
  echo "dry-run이라 복사도 기록도 하지 않았어요."
  exit 0
fi

# 사진만 있고 사진 정보가 없으면 폴더, 태그, 메모, 고친 날짜를 잃는다. 그래서 둘 다 돼야 백업으로 친다.
# 서버에 남기면 30일 동안 백업 알림이 오지 않으니, 한쪽이라도 실패하면 남기지 않는다.
if [[ "$d1_saved" != true ]]; then
  echo "D1(사진 정보)을 남기지 못해서 서버에 기록하지 않았어요. 위의 오류를 보고 다시 실행해 주세요." >&2
  [[ "$copied" == true ]] && echo "사진 복사는 끝났어요. 다시 실행하면 받은 사진은 건너뛰어요." >&2
fi
if [[ "$copied" != true ]]; then
  echo "복사가 끝나지 않아서 서버에 기록하지 않았어요. 다시 실행하면 받지 못한 파일부터 이어서 받아요." >&2
  echo "\"immutable file modified\"가 보이면 디스크에 있는 원본과 R2의 같은 이름 파일이 달라요. 디스크의 파일을 지우지 말고 먼저 어느 쪽이 맞는지 봐 주세요." >&2
fi
[[ "$copied" == true && "$d1_saved" == true ]] || exit 1

# 끝난 시각은 서버가 받은 때로 정한다. 그래서 복사가 끝나자마자 부른다.
# 토큰은 인자가 아니라 표준 입력의 헤더(-H @-)로 넘긴다. 인자는 ps로 다른 프로세스가 볼 수 있다. printf는 셸 안에서 돈다.
backup_auth_header() {
  [[ -z "${CHAENPICS_BACKUP_TOKEN:-}" ]] || printf 'Authorization: Bearer %s\n' "$CHAENPICS_BACKUP_TOKEN"
}
if ! backup_auth_header | curl --fail-with-body --silent --show-error --max-time 30 \
  -X POST -H "content-type: application/json" -H @- --data "{}" \
  "${CHAENPICS_API_URL%/}/backups"; then
  echo >&2
  echo "복사는 끝났지만 서버에 기록하지 못했어요. 서버를 켜고 다시 실행해 주세요. 이미 받은 파일은 건너뛰어요." >&2
  exit 1
fi
echo
echo "백업을 마치고 서버에 기록했어요."
