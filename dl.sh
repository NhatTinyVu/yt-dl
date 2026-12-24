#!/usr/bin/env bash
# ytsub.sh — tải YouTube video (kể cả Shorts) + tạo bản softsub & hardsub
# Chạy được trên macOS (bash 3.2) và Linux/Omarchy (bash 5.x)
#
# Dùng:
#   ./ytsub.sh                          # interactive
#   ./ytsub.sh <URL>                    # URL từ argv
#   SUB_LANG=vi RES=1080 FONT_SIZE=16 ./ytsub.sh <URL>   # non-interactive
#
# Env tuỳ chọn:
#   FFMPEG=/path/to/ffmpeg   ép dùng binary cụ thể
#   FONT_NAME="DejaVu Sans"  ép font cho hardsub
#   HWACCEL=auto             dùng videotoolbox (mac) / nvenc (NVIDIA) thay libx264
#   OUT_DIR=./output         thư mục output

#!/usr/bin/env bash
# ytsub.sh — tải YouTube video (kể cả Shorts) + tạo bản softsub & hardsub
# Chạy được trên macOS (bash 3.2) và Linux/Omarchy (bash 5.x)
#
# Dùng:
#   ./ytsub.sh                          # interactive
#   ./ytsub.sh <URL>                    # URL từ argv
#   SUB_LANG=vi RES=1080 FONT_SIZE=16 ./ytsub.sh <URL>   # non-interactive
#
# Env tuỳ chọn:
#   FFMPEG=/path/to/ffmpeg   ép dùng binary cụ thể
#   FONT_NAME="DejaVu Sans"  ép font cho hardsub
#   HWACCEL=auto             dùng videotoolbox (mac) / nvenc (NVIDIA) thay libx264
#   OUT_DIR=./output         thư mục output

set -euo pipefail

OS="$(uname -s)"
OUT_DIR="${OUT_DIR:-./output}"
HWACCEL="${HWACCEL:-none}"

die() {
  printf '❌ %s\n' "$1" >&2
  exit 1
}

hint_install() {
  case "$OS" in
  Darwin) printf '   brew install %s\n' "$1" >&2 ;;
  Linux)
    if command -v pacman >/dev/null 2>&1; then
      printf '   sudo pacman -S --needed %s\n' "$1" >&2
    else
      printf '   cài %s bằng package manager của distro\n' "$1" >&2
    fi
    ;;
  esac
}

# ===== Dependencies =====
command -v yt-dlp >/dev/null 2>&1 || {
  printf '❌ Thiếu yt-dlp\n' >&2
  hint_install yt-dlp
  exit 1
}

pick_ffmpeg() {
  if [[ -n "${FFMPEG:-}" ]]; then
    printf '%s' "$FFMPEG"
  elif [[ -x "$HOME/bin/ffmpeg" ]]; then
    printf '%s' "$HOME/bin/ffmpeg"
  else
    printf '%s' "ffmpeg"
  fi
}
FFMPEG="$(pick_ffmpeg)"
command -v "$FFMPEG" >/dev/null 2>&1 || {
  printf '❌ Không tìm thấy ffmpeg (%s)\n' "$FFMPEG" >&2
  hint_install ffmpeg
  exit 1
}

# NB: không dùng `ffmpeg ... | grep -q` — grep -q thoát sớm, ffmpeg dính SIGPIPE (141),
# `set -o pipefail` biến nó thành lỗi giả. Capture ra biến rồi grep herestring.
FFMPEG_FILTERS="$("$FFMPEG" -hide_banner -filters 2>/dev/null || true)"
if ! grep -qE '[[:space:]]subtitles[[:space:]]' <<<"$FFMPEG_FILTERS"; then
  printf '❌ ffmpeg (%s) không có filter "subtitles" (thiếu libass).\n' "$FFMPEG" >&2
  case "$OS" in
  Darwin) printf '   Tải static build: https://evermeet.cx/ffmpeg/ -> ~/bin/ffmpeg\n' >&2 ;;
  Linux) printf '   Arch: sudo pacman -S ffmpeg   (bản chính thức đã có libass)\n' >&2 ;;
  esac
  exit 1
fi
printf '==> ffmpeg: %s (%s)\n' "$FFMPEG" "$OS"

# ===== Input =====
URL="${1:-${URL:-}}"
if [[ -z "$URL" ]]; then read -r -p "YouTube URL: " URL; fi
[[ -n "$URL" ]] || die "URL rỗng"

if [[ -z "${SUB_LANG:-}" ]]; then read -r -p "Subtitle language (vd: vi, en, en-orig, vi-orig): " SUB_LANG; fi
[[ -n "$SUB_LANG" ]] || die "Chưa chọn ngôn ngữ phụ đề"

if [[ -z "${RES:-}" ]]; then read -r -p "Độ phân giải (720/1080): " RES; fi
[[ "$RES" == "720" || "$RES" == "1080" ]] || die "Chỉ hỗ trợ 720 hoặc 1080"

if [[ -z "${FONT_SIZE:-}" ]]; then read -r -p "Font size phụ đề (Enter = 14): " FONT_SIZE; fi
FONT_SIZE="${FONT_SIZE:-14}"
[[ "$FONT_SIZE" =~ ^[0-9]+$ ]] || die "Font size phải là số nguyên"

# [NEW] Lệch thời gian phụ đề, đơn vị GIÂY. Âm = sub hiện sớm hơn, dương = trễ hơn.
# Vd: SUB_DELAY=-0.2 ./yt-sub.sh <url>   (0 = không chỉnh)
SUB_DELAY="${SUB_DELAY:--0.4}"
[[ "$SUB_DELAY" =~ ^-?[0-9]*\.?[0-9]+$ ]] || die "SUB_DELAY phải là số giây, vd -0.2"
printf '==> Sub offset: %ss\n' "$SUB_DELAY"

# ISO 639-1 -> 639-2 cho metadata MP4/QuickTime
LANG_BASE="${SUB_LANG%%-*}"
case "$LANG_BASE" in
vi) LANG3="vie" ;;
en) LANG3="eng" ;;
ko) LANG3="kor" ;;
ja) LANG3="jpn" ;;
zh) LANG3="chi" ;;
fr) LANG3="fre" ;;
de) LANG3="deu" ;;
es) LANG3="spa" ;;
th) LANG3="tha" ;;
ru) LANG3="rus" ;;
*) LANG3="$LANG_BASE" ;;
esac

# ===== Font cho hardsub (khác nhau giữa mac & Linux) =====
resolve_font() {
  if [[ -n "${FONT_NAME:-}" ]]; then
    printf '%s' "$FONT_NAME"
    return
  fi
  if [[ "$OS" == "Darwin" ]]; then
    printf '%s' "Helvetica"
    return
  fi
  if command -v fc-match >/dev/null 2>&1; then
    local f
    f="$(fc-match -f '%{family[0]}' 'sans-serif' 2>/dev/null || true)"
    if [[ -n "$f" ]]; then
      printf '%s' "$f"
      return
    fi
  fi
  printf '%s' "DejaVu Sans"
}
FONT="$(resolve_font)"
printf '==> Font hardsub: %s | size %s\n' "$FONT" "$FONT_SIZE"

# ===== Encoder cho hardsub =====
pick_venc() {
  if [[ "$HWACCEL" != "auto" ]]; then
    printf '%s' "libx264"
    return
  fi
  local encs
  encs="$("$FFMPEG" -hide_banner -encoders 2>/dev/null || true)"
  if [[ "$OS" == "Darwin" ]] && grep -q h264_videotoolbox <<<"$encs"; then
    printf '%s' "h264_videotoolbox"
    return
  fi
  if grep -q h264_nvenc <<<"$encs" && command -v nvidia-smi >/dev/null 2>&1; then
    printf '%s' "h264_nvenc"
    return
  fi
  printf '%s' "libx264"
}
VENC="$(pick_venc)"

VENC_ARGS=()
case "$VENC" in
libx264) VENC_ARGS=(-c:v libx264 -preset medium -crf 20 -pix_fmt yuv420p) ;;
h264_nvenc) VENC_ARGS=(-c:v h264_nvenc -preset p5 -tune hq -rc vbr -cq 21 -b:v 0 -pix_fmt yuv420p) ;;
h264_videotoolbox)
  if [[ "$RES" == "1080" ]]; then VBR=8M; else VBR=5M; fi
  VENC_ARGS=(-c:v h264_videotoolbox -b:v "$VBR" -pix_fmt yuv420p)
  ;;
esac
printf '==> Video encoder: %s\n' "$VENC"

mkdir -p "$OUT_DIR"
TMPDIR_LOCAL="$(mktemp -d "${TMPDIR:-/tmp}/ytsub.XXXXXX")"
trap 'rm -rf "$TMPDIR_LOCAL"' EXIT

# [NEW] YouTube bắt giải JS challenge (n/sig). Thiếu solver script -> yt-dlp rơi về
# client tv/visionos, có video nhưng KHÔNG có danh sách phụ đề.
# --remote-components ejs:github: cho yt-dlp tự tải solver script (yt-dlp-ejs) từ GitHub.
# Nếu đã cài yt-dlp-ejs (pipx install "yt-dlp[default]") thì có thể đặt YTDLP_EJS=0.
YTDLP_ARGS=()
if [[ "${YTDLP_EJS:-1}" == "1" ]]; then
  YTDLP_ARGS+=(--remote-components ejs:github)
fi
# [CHANGED] Cookies trình duyệt: tránh "not a bot" + 429 khi tải sub dịch máy.
#   Linux mặc định: chromium+gnomekeyring (Hyprland/Omarchy làm yt-dlp đoán sai keyring)
#   Đổi:  YTDLP_COOKIES=firefox | "chromium+gnomekeyring:Profile 1" | ~/cookies.txt
#   Tắt:  YTDLP_COOKIES=none
if [[ -z "${YTDLP_COOKIES+x}" && "$OS" == "Linux" ]]; then
  YTDLP_COOKIES="chromium+gnomekeyring"
fi
[[ "${YTDLP_COOKIES:-}" == "none" ]] && YTDLP_COOKIES=""

# [CHANGED] Chọn bản yt-dlp. Máy có thể có NHIỀU bản (vd mise pipx + pacman), mỗi bản một
# Python/venv riêng -> thư viện tuỳ chọn khác nhau. Hỏi từng bản qua "yt-dlp -v" (dòng
# "[debug] Optional libraries") rồi chọn bản đầu tiên có đủ thứ cần (secretstorage khi dùng
# cookies gnomekeyring). Ép bản cụ thể: YTDLP_BIN=/usr/bin/yt-dlp
probe_libs() { # $1 = binary -> in dòng Optional libraries
  local out l
  out="$("$1" -v 2>&1 || true)"
  while IFS= read -r l; do
    case "$l" in *"Optional libraries:"*)
      printf '%s' "${l#*Optional libraries: }"
      return
      ;;
    esac
  done <<<"$out"
}
lib_in() { # $1 = tên lib, $2 = danh sách
  [[ ", $2," == *", $1-"* || ", $2," == *", $1,"* ]]
}

NEED_LIB=""
[[ "${YTDLP_COOKIES:-}" == *+gnomekeyring* ]] && NEED_LIB="secretstorage"

if [[ -n "${YTDLP_BIN:-}" ]]; then
  CANDIDATES=("$YTDLP_BIN")
else
  CANDIDATES=()
  for c in "$(command -v yt-dlp)" /usr/bin/yt-dlp /usr/local/bin/yt-dlp; do
    [[ -x "$c" ]] || continue
    dup=0
    for e in ${CANDIDATES[@]+"${CANDIDATES[@]}"}; do [[ "$e" == "$c" ]] && dup=1; done
    ((dup)) || CANDIDATES+=("$c")
  done
fi

YTDLP_BIN=""
YTDLP_LIBS=""
ALL_PROBES=""
for c in "${CANDIDATES[@]}"; do
  libs="$(probe_libs "$c")"
  ALL_PROBES+="     $c -> ${libs:-?}"$'\n'
  if [[ -z "$YTDLP_BIN" ]]; then # bản đầu tiên làm dự phòng
    YTDLP_BIN="$c"
    YTDLP_LIBS="$libs"
  fi
  if [[ -z "$NEED_LIB" ]] || lib_in "$NEED_LIB" "$libs"; then
    YTDLP_BIN="$c"
    YTDLP_LIBS="$libs"
    break
  fi
done
ytdlp() { "$YTDLP_BIN" "$@"; }
py_has() {
  [[ -z "$YTDLP_LIBS" ]] && return 0 # không đọc được -> không chặn
  lib_in "$1" "$YTDLP_LIBS"
}
printf '==> yt-dlp: %s\n' "$YTDLP_BIN"

hint_py_pkg() { # $1 = module python, $2 = tên gói Arch
  case "$OS" in
  Darwin) printf '   pipx inject yt-dlp %s   (hoặc: brew reinstall yt-dlp)\n' "$1" >&2 ;;
  Linux)
    if command -v pacman >/dev/null 2>&1; then
      printf '   sudo pacman -S --needed %s\n' "$2" >&2
    else
      printf '   pip install %s   (hoặc gói python3-%s của distro)\n' "$1" "$1" >&2
    fi
    ;;
  esac
}

if [[ -n "${YTDLP_COOKIES:-}" ]]; then
  # gnomekeyring cần module secretstorage, thiếu -> 0 cookie giải mã được
  if [[ "$YTDLP_COOKIES" == *+gnomekeyring* ]] && ! py_has secretstorage; then
    printf '❌ Thiếu module python "secretstorage" để đọc cookies từ gnome-keyring. Cài:\n' >&2
    hint_py_pkg secretstorage python-secretstorage
    printf '   Các bản yt-dlp tìm thấy và thư viện của từng bản:\n%s' "$ALL_PROBES" >&2
    printf '   (gói pacman chỉ vào Python hệ thống -> dùng được với /usr/bin/yt-dlp.\n' >&2
    printf '    Nếu chưa có: sudo pacman -S --needed yt-dlp python-secretstorage)\n' >&2
    printf '   (hoặc chạy không cookies: YTDLP_COOKIES=none %s)\n' "$0" >&2
    exit 1
  fi
  printf '==> Cookies: %s\n' "$YTDLP_COOKIES"
  if [[ -f "$YTDLP_COOKIES" ]]; then
    YTDLP_ARGS+=(--cookies "$YTDLP_COOKIES")
  else
    YTDLP_ARGS+=(--cookies-from-browser "$YTDLP_COOKIES")
  fi
fi
# [NEW] curl_cffi cho yt-dlp giả lập trình duyệt (bớt bị nghi bot). Không bắt buộc -> chỉ nhắc.
if ! py_has curl_cffi; then
  printf '⚠️  Nên cài curl_cffi (yt-dlp giả lập trình duyệt, bớt bị chặn):\n' >&2
  hint_py_pkg curl_cffi python-curl_cffi
fi
if ! command -v node >/dev/null 2>&1 && ! command -v deno >/dev/null 2>&1; then
  printf '⚠️  Không có node/deno -> yt-dlp không giải được JS challenge. Cài:\n' >&2
  hint_install nodejs
fi
if command -v node >/dev/null 2>&1 && ! command -v deno >/dev/null 2>&1; then
  YTDLP_ARGS+=(--js-runtimes node) # deno bật sẵn mặc định, node phải bật tay
fi

# ===== YouTube ID =====
# [CHANGED] Tách ID thẳng từ URL (không cần mạng): watch?v=, shorts/, youtu.be/, embed/, live/
# rồi chuẩn hoá về watch?v=ID (bỏ &list=, ?si=, &t=...). Shorts cũng tải bằng URL watch được.
YT_ID_RE='(^|[?&/]v=|/shorts/|youtu\.be/|/embed/|/live/|/v/)([A-Za-z0-9_-]{11})([?&#/]|$)'
PREFIX=""
if [[ "$URL" =~ $YT_ID_RE ]]; then
  PREFIX="${BASH_REMATCH[2]}"
  URL="https://www.youtube.com/watch?v=${PREFIX}"
else
  # URL lạ -> nhờ yt-dlp, và KHÔNG giấu lỗi để biết vì sao hỏng
  ID_ERR="$TMPDIR_LOCAL/id.err"
  PREFIX="$(ytdlp ${YTDLP_ARGS[@]+"${YTDLP_ARGS[@]}"} --no-warnings --skip-download --no-playlist \
    --ignore-no-formats-error --print '%(id)s' "$URL" 2>"$ID_ERR" || true)"
  PREFIX="${PREFIX%%$'\n'*}" # lấy dòng đầu, không dùng `| head` (SIGPIPE + pipefail)
  if [[ -z "$PREFIX" ]]; then
    cat "$ID_ERR" >&2
    die "Không lấy được video ID (lỗi yt-dlp ở trên)"
  fi
fi
printf '==> ID: %s\n==> URL: %s\n' "$PREFIX" "$URL"

# ===== Download =====
# [CHANGED] --sub-langs là regex (yt-dlp tự neo đầu/cuối): "en" khớp en, en-US, en-GB, en-orig
# nhưng KHÔNG khớp bản dịch máy kiểu "ar-en-US" (bắt đầu bằng mã khác).
# -S "res:$RES" dùng CHIỀU NHỎ NHẤT của khung hình -> đúng cho cả Shorts (dọc 1080x1920)
printf '==> Tải video ~%sp (H.264/AAC) + phụ đề (%s)...\n' "$RES" "$SUB_LANG"
SUB_ARGS=(--write-subs --write-auto-subs --sub-langs "${SUB_LANG}(-[A-Za-z0-9]+)*" --convert-subs srt)
# [CHANGED] stderr ghi ra log để bắt lỗi 429 (in lại ra màn hình ngay sau đó)
YTDLP_LOG="$TMPDIR_LOCAL/yt-dlp.log"
ytdlp ${YTDLP_ARGS[@]+"${YTDLP_ARGS[@]}"} \
  --no-playlist \
  -f "bv*+ba/b" \
  -S "res:${RES},vcodec:h264,acodec:aac" \
  --merge-output-format mp4 \
  "${SUB_ARGS[@]}" \
  -o "$OUT_DIR/%(id)s.%(ext)s" \
  "$URL" 2>"$YTDLP_LOG" || true
cat "$YTDLP_LOG" >&2

# [NEW] YouTube nghi bot (thường đi kèm 429 ở cấp trang, không phải sub) -> retry vô ích, dừng ngay
if grep -q 'to confirm you.*not a bot' "$YTDLP_LOG"; then
  printf '\n❌ YouTube chặn IP này như bot (cookies đang dùng: %s).\n' "${YTDLP_COOKIES:-không có}" >&2
  printf '   - Kiểm tra trình duyệt đã đăng nhập YouTube; dòng "Extracted N cookies" phía trên phải có N > 0\n' >&2
  printf '   - Khác trình duyệt/profile: YTDLP_COOKIES="firefox" hoặc "chromium+gnomekeyring:Profile 1"\n' >&2
  printf '   Nếu vừa bị chặn: đợi một lúc (vài chục phút) trước khi thử lại.\n' >&2
  exit 1
fi

# [NEW] Sub dịch máy (vi-en-US, pt-en-US...) hay dính HTTP 429. Maintainer yt-dlp xác nhận
# chờ >= 60s trước khi tải sub thì qua được -> chỉ tải lại phần sub, có --sleep-subtitles.
#   SUB_RETRY_SLEEP=60 (giây chờ)   SUB_RETRIES=2 (số lần thử lại, 0 = tắt)
SUB_RETRY_SLEEP="${SUB_RETRY_SLEEP:-60}"
SUB_RETRIES="${SUB_RETRIES:-2}"
try=0
# [CHANGED] Chỉ retry khi 429 nằm ở bước tải SUB, không phải 429 của trang/video
while grep -q 'Unable to download video subtitles.*HTTP Error 429' "$YTDLP_LOG" && ((try < SUB_RETRIES)); do
  try=$((try + 1))
  printf '==> Sub bị 429 (rate limit). Thử lại %s/%s, chờ %ss...\n' "$try" "$SUB_RETRIES" "$SUB_RETRY_SLEEP"
  ytdlp ${YTDLP_ARGS[@]+"${YTDLP_ARGS[@]}"} \
    --no-playlist --skip-download \
    "${SUB_ARGS[@]}" \
    --sleep-subtitles "$SUB_RETRY_SLEEP" \
    -o "$OUT_DIR/%(id)s.%(ext)s" \
    "$URL" 2>"$YTDLP_LOG" || true
  cat "$YTDLP_LOG" >&2
done

# ===== Locate video =====
VIDEO=""
for ext in mp4 mkv webm; do
  if [[ -f "$OUT_DIR/$PREFIX.$ext" ]]; then
    VIDEO="$OUT_DIR/$PREFIX.$ext"
    break
  fi
done
[[ -n "$VIDEO" ]] || die "Không tìm thấy file video đã tải"

# ===== Locate subtitle (CHỈ nhận đúng ngôn ngữ đã chọn) =====
# [CHANGED] Ưu tiên: đúng mã (en) > en-orig > biến thể vùng bất kỳ (en-US, en-GB...)
SUB=""
for f in "$OUT_DIR/$PREFIX.$SUB_LANG.srt" "$OUT_DIR/$PREFIX.$SUB_LANG-orig.srt" "$OUT_DIR/$PREFIX.$SUB_LANG"-*.srt; do
  if [[ -f "$f" ]]; then
    SUB="$f"
    break
  fi
done

# Không có sub thật -> dừng, giữ video gốc, KHÔNG ép sub khác vào
if [[ -z "$SUB" ]]; then
  printf '⚠️  Không tải được phụ đề "%s".\n' "$SUB_LANG" >&2
  # [NEW] Phân biệt "video thật sự không có sub" với "yt-dlp không lấy được danh sách sub"
  printf '   Xem các ngôn ngữ có sẵn bằng lệnh:\n\n' >&2
  # [CHANGED] in đúng binary script đang dùng (gõ "yt-dlp" trần có thể ra bản mise thiếu thư viện)
  printf '%s %s --list-subs "%s"\n\n' "$YTDLP_BIN" "${YTDLP_ARGS[*]-}" "$URL" >&2
  printf '   Nếu log có "n challenge solving failed" -> cập nhật yt-dlp (yt-dlp -U hoặc pacman -Syu)\n' >&2
  printf '✅ Chỉ giữ video gốc: %s\n' "$VIDEO"
  exit 0
fi

printf '==> Video: %s\n==> Subtitle: %s\n' "$VIDEO" "$SUB"

# ===== 1. Softsub =====
SOFT="$OUT_DIR/${PREFIX}_softsub.mp4"
printf '==> Softsub: %s\n' "$SOFT"
# [CHANGED] -itsoffset trước input sub để dịch timestamp sub theo SUB_DELAY
"$FFMPEG" -hide_banner -loglevel warning -stats -y \
  -i "$VIDEO" -itsoffset "$SUB_DELAY" -i "$SUB" \
  -map 0:v:0 -map 0:a:0 -map 1:0 \
  -c:v copy -c:a copy -c:s mov_text \
  -metadata:s:s:0 language="$LANG3" \
  -disposition:s:0 default \
  -movflags +faststart \
  "$SOFT"

# ===== 2. Hardsub =====
HARD="$OUT_DIR/${PREFIX}_hardsub.mp4"
printf '==> Hardsub: %s (re-encode, hơi lâu)...\n' "$HARD"
# Copy sub sang path "sạch" trong tmp để không phải escape ':' '\' trong filtergraph
SUB_TMP="$TMPDIR_LOCAL/sub.srt"
cp "$SUB" "$SUB_TMP"
# [CHANGED] Bọc filter subtitles giữa 2 setpts: dịch PTS video đi -SUB_DELAY trước khi vẽ sub,
# rồi trả PTS về như cũ -> sub lệch theo SUB_DELAY, video/audio giữ nguyên.
"$FFMPEG" -hide_banner -loglevel warning -stats -y \
  -i "$VIDEO" \
  -vf "setpts=PTS-(${SUB_DELAY})/TB,subtitles=filename='${SUB_TMP}':force_style='FontName=${FONT},FontSize=${FONT_SIZE},Outline=1,Shadow=0',setpts=PTS+(${SUB_DELAY})/TB" \
  "${VENC_ARGS[@]}" \
  -c:a copy \
  -movflags +faststart \
  "$HARD"

printf '\n✅ Hoàn tất!\n   - Softsub: %s\n   - Hardsub: %s\n' "$SOFT" "$HARD"
