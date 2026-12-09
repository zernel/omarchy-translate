#!/usr/bin/env bash
# Backend for zernel.translate.
#
# Reads the source text from $TRANSLATE_TEXT, calls an OpenAI-compatible
# chat-completions endpoint, and prints the translation on stdout. Errors go
# to stderr with a non-zero exit code.
#
# Usage: translate.sh [--to auto|en|zh]
# Config: $TRANSLATE_CONFIG (default ~/.config/omarchy/translate.json)

set -u -o pipefail

config="${TRANSLATE_CONFIG:-$HOME/.config/omarchy/translate.json}"
to="auto"

while (( $# )); do
  case "$1" in
    --to) to="${2:-auto}"; shift 2 ;;
    *) shift ;;
  esac
done

fail() {
  printf '%s\n' "$*" >&2
  exit 1
}

command -v jq >/dev/null 2>&1 || fail "缺少 jq，请先安装 jq。"
command -v curl >/dev/null 2>&1 || fail "缺少 curl，请先安装 curl。"

text="${TRANSLATE_TEXT-}"
if [[ -z "${text//[[:space:]]/}" ]]; then
  fail "没有可翻译的文字。"
fi

read_cfg() {
  jq -r --arg k "$1" '.[$k] // empty' "$config" 2>/dev/null
}

base="$(read_cfg baseUrl)"
[[ -n $base ]] || base="https://api.openai.com/v1"
# The key and the selected text travel with this request; plain HTTP is only
# acceptable to a loopback service.
lower_base="${base,,}"
if [[ $lower_base != https://* ]]; then
  if [[ ! $lower_base =~ ^http://(localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])(:[0-9]+)?(/|$) ]]; then
    fail "远程接口必须使用 https://；本地服务可以用 http://。"
  fi
fi
api_key="$(read_cfg apiKey)"
model="$(read_cfg model)"
[[ -n $model ]] || model="gpt-4o-mini"
# Empty (unset or null) means "let the model use its default". This matters for
# newer reasoning models, which reject any explicit temperature but 1.
temperature="$(read_cfg temperature)"
extra="$(read_cfg systemPrompt)"
timeout="$(read_cfg timeout)"
[[ $timeout =~ ^[0-9]+$ ]] || timeout=60

if [[ $to != en && $to != zh ]]; then
  if printf '%s' "$text" | LC_ALL=C.UTF-8 grep -qP '[\x{3400}-\x{4DBF}\x{4E00}-\x{9FFF}]'; then
    to="en"
  else
    to="zh"
  fi
fi

if [[ $to == en ]]; then
  language="natural, idiomatic English"
else
  language="natural, idiomatic Simplified Chinese (简体中文)"
fi

system="You are a precise professional translator. Translate the user's text into $language. Preserve the original meaning, tone, formatting and any code or proper nouns. Output only the translation itself: no quotes, labels, notes or explanations."
if [[ -n $extra ]]; then
  system="$system Additional instruction: $extra"
fi

# Accept a base URL with or without the /chat/completions suffix.
case "$base" in
  */chat/completions) url="$base" ;;
  *) url="${base%/}/chat/completions" ;;
esac

build_body() {
  if [[ $1 == with-temperature ]]; then
    jq -cn --arg m "$model" --rawfile s "$work_dir/system" --rawfile t "$work_dir/text" --argjson temp "$temperature" \
      '{model:$m,messages:[{role:"system",content:$s},{role:"user",content:$t}],temperature:$temp,stream:false}'
  else
    jq -cn --arg m "$model" --rawfile s "$work_dir/system" --rawfile t "$work_dir/text" \
      '{model:$m,messages:[{role:"system",content:$s},{role:"user",content:$t}],stream:false}'
  fi
}

# Keep the prompt text and the API key out of the process list: jq reads the
# system prompt and the source text from owner-only files, and curl reads the
# body and the Authorization header from owner-only files.
umask 077
runtime_dir="${XDG_RUNTIME_DIR:-${TMPDIR:-/tmp}}"
work_dir="$(mktemp -d "$runtime_dir/zernel-translate.XXXXXX")" || fail "无法创建临时目录。"
trap 'rm -rf "$work_dir"' EXIT

printf '%s' "$system" >"$work_dir/system" || fail "无法写入临时文件。"
printf '%s' "$text" >"$work_dir/text" || fail "无法写入临时文件。"

if [[ -n $temperature ]]; then
  if ! build_body with-temperature >"$work_dir/body" 2>/dev/null; then
    fail "temperature 配置无效：$temperature"
  fi
else
  build_body without-temperature >"$work_dir/body"
fi

if [[ -n $api_key ]]; then
  printf 'Authorization: Bearer %s\n' "$api_key" >"$work_dir/headers" || fail "无法写入临时文件。"
fi

auth=()
[[ -n $api_key ]] && auth=(-H @"$work_dir/headers")

send() {
  curl -sS --max-time "$timeout" -w '\n%{http_code}' \
    "${auth[@]}" \
    -H "Content-Type: application/json" \
    --data-binary @"$work_dir/body" \
    "$url" 2>/dev/null
}

if ! response="$(send)"; then
  fail "无法连接 API：$base"
fi

code="${response##*$'\n'}"
payload="${response%$'\n'*}"

# Some reasoning models only accept the default temperature. Drop ours and
# retry once instead of making the user hunt for the right setting.
if [[ $code != 2* && -n $temperature ]] && grep -qi 'temperature' <<<"$payload"; then
  build_body without-temperature >"$work_dir/body"
  if ! response="$(send)"; then
    fail "无法连接 API：$base"
  fi
  code="${response##*$'\n'}"
  payload="${response%$'\n'*}"
fi

if [[ $code != 2* ]]; then
  message="$(jq -r '.error.message // .message // .error // empty' <<<"$payload" 2>/dev/null)"
  [[ -n $message ]] || message="HTTP $code"
  fail "API 返回错误：$message"
fi

translated="$(jq -r '
  if (.choices[0].message.content | type) == "array"
  then ([.choices[0].message.content[]? | .text // empty] | join(""))
  else (.choices[0].message.content // .choices[0].text // empty)
  end' <<<"$payload" 2>/dev/null)"

if [[ -z "${translated//[[:space:]]/}" ]]; then
  fail "模型没有返回译文。检查模型名与接口是否兼容 OpenAI。"
fi

printf '%s\n' "$translated"
