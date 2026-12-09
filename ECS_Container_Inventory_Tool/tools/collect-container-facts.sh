#!/bin/sh
# collect-container-facts.sh - 実際のコンテナの中で実行し、導入されているものを「タブ区切り」で出力する。
# 出力をそのままファイルに保存し、Invoke-ContainerInventory.ps1 の -Evidence (実機) / -Baseline (素のベースイメージ) に渡す。
#
# 使い方 (POSIX sh。bash が無くても動く。読み取りだけで、コンテナの中身は変更しない):
#   ECS Exec : aws ecs execute-command --cluster <クラスター> --task <タスクID> --container <コンテナ名> --interactive --command "/bin/sh"
#              → 表示されたシェルにこのファイルの内容を貼り付けて実行し、出力をコピーして facts.tsv に保存
#   docker   : docker run --rm -i --entrypoint /bin/sh <イメージ> -s < collect-container-facts.sh > facts.tsv
#   引数     : sh collect-container-facts.sh [サービス名] [確認するパス ...]
# ツールが生成する check_<サービス>_*.sh は、先頭で INV_SERVICE / INV_PATHS / INV_CMDS を設定してからこの処理を実行する。

SVC="${INV_SERVICE:-}"
if [ -z "$SVC" ] && [ $# -gt 0 ]; then SVC="$1"; shift; fi
printf 'META\tservice\t%s\n' "$SVC"
printf 'META\tdate\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)"
printf 'META\thostname\t%s\n' "$(cat /etc/hostname 2>/dev/null)"
if [ -r /etc/os-release ]; then
  ( . /etc/os-release; printf 'OS\t%s\t%s\n' "$PRETTY_NAME" "$VERSION_ID" )
fi
if [ -r /etc/redhat-release ]; then printf 'META\tredhat-release\t%s\n' "$(cat /etc/redhat-release)"; fi
printf 'USER\t%s\n' "$(id 2>/dev/null)"

# Java
if command -v java >/dev/null 2>&1; then
  java -version 2>&1 | { IFS= read -r l; printf 'JAVA\t%s\n' "$l"; }
fi
if [ -n "${JAVA_HOME:-}" ] && [ -r "$JAVA_HOME/release" ]; then
  printf 'META\tjava-release\t%s\n' "$(grep '^JAVA_VERSION=' "$JAVA_HOME/release" 2>/dev/null)"
fi

# JBoss EAP
JH="${JBOSS_HOME:-}"
if [ -z "$JH" ]; then for d in /opt/server /opt/eap /opt/jboss-eap* /opt/jboss/eap; do if [ -d "$d/modules" ]; then JH="$d"; break; fi; done; fi
if [ -n "$JH" ] && [ -d "$JH" ]; then
  printf 'META\tjboss-home\t%s\n' "$JH"
  if [ -r "$JH/version.txt" ]; then { IFS= read -r l < "$JH/version.txt"; printf 'EAP\t%s\n' "$l"; }; fi
  if [ -d "$JH/modules" ] && command -v find >/dev/null 2>&1; then
    find "$JH/modules" -name module.xml 2>/dev/null | while IFS= read -r f; do
      n=$(sed -n 's/.*<module[-a-z]*[^>]* name="\([^"]*\)".*/\1/p' "$f" 2>/dev/null | sed -n 1p)
      [ -n "$n" ] && printf 'MODULE\t%s\n' "$n"
    done
  fi
  if [ -d "$JH/standalone/deployments" ]; then
    for f in "$JH/standalone/deployments"/* "$JH/standalone/deployments"/.[!.]*; do [ -e "$f" ] && printf 'DEPLOY\t%s\n' "${f##*/}"; done
  fi
fi

# OS パッケージ
if command -v rpm >/dev/null 2>&1; then
  rpm -qa --qf 'RPM\t%{NAME}\t%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null
fi

# コマンド
CMDS="java keytool curl wget jq aws unzip tar gzip ps top vi vim less nc ncat telnet ssh openssl python3 pip3 bash sh microdnf dnf yum rpm find sed grep ${INV_CMDS:-}"
for c in $CMDS; do
  p=$(command -v "$c" 2>/dev/null)
  if [ -n "$p" ]; then printf 'CMD\t%s\t%s\n' "$c" "$p"; else printf 'CMDMISS\t%s\n' "$c"; fi
done

# パス (INV_PATHS は改行区切り、引数でも指定可)
check_path() {
  if [ -e "$1" ] || [ -L "$1" ]; then
    i=$(stat -c '%A %U:%G %s' "$1" 2>/dev/null || ls -ld "$1" 2>/dev/null)
    printf 'FILE\t%s\t%s\n' "$1" "$i"
  else
    printf 'FILEMISS\t%s\n' "$1"
  fi
}
if [ -n "${INV_PATHS:-}" ]; then printf '%s\n' "$INV_PATHS" | while IFS= read -r p; do [ -n "$p" ] && check_path "$p"; done; fi
for p in "$@"; do check_path "$p"; done

# 待ち受けポート (ss がある場合のみ)
if command -v ss >/dev/null 2>&1; then
  ss -ltnH 2>/dev/null | while read -r st rq sq local rest; do printf 'LISTEN\t%s\n' "$local"; done
fi

# 環境変数は名前だけ (値は出さない)
env | sed -n 's/^\([A-Za-z_][A-Za-z0-9_]*\)=.*/ENVKEY\t\1/p'
printf 'META\tend\tok\n'
