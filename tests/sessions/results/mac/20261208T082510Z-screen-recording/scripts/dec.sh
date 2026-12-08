#!/bin/bash
cd "$1"
{
echo "# TCC decisions pulled from tcc.log (ScreenCapture requests with responsible client and result, prompt/notify lines), by capture"
while IFS='|' read -r a b label; do
  echo; echo "===== $a - $b  $label"
  awk -v a="$a" -v b="$b" '$2>=a && $2<=b' tcc.log \
    | grep -E 'Handling access request to kTCCServiceScreenCapture|does not allow prompting|Notifying for access|AUTHREQ_RESULT: msgID=[0-9.]+, authValue' \
    | grep -E 'kTCCServiceScreenCapture|prompting|Notifying|AUTHREQ_RESULT' \
    | sed -E 's/^([0-9-]+ [0-9:.]+)\+0000 +0x[0-9a-f]+ +[A-Za-z]+ +0x[0-9a-f]+ +[0-9]+ +[0-9]+ +/\1 /' | cut -c1-440 | head -12
done <<'LIST'
08:28:45|08:28:46.6|4a/4b screencapture from the session shell (claude responsible, denied)
08:29:45|08:29:52|4c ffmpeg avfoundation from the session shell
08:33:08|08:33:25|4d simctl recordVideo from the session shell
08:33:43|08:33:44.1|6 keep: LaunchAgent /bin/zsh -c 'screencapture ...; echo done' (zsh responsible, allowed)
08:33:53.6|08:33:54.2|6 exec: LaunchAgent /bin/zsh -c 'exec screencapture ...' (zsh still responsible, allowed)
LIST
} > tcc-decisions.txt
