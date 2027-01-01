#!/bin/sh
# Writes Local.xcconfig with the team of your Apple developer certificate, then generates the project.
# With several teams: sh scripts/setup.sh TEAMID
set -e
cd "$(dirname "$0")/.."
team="$1"
if [ -z "$team" ]; then
    # The team is the certificate's organizational unit.
    teams=$(security find-certificate -a -c "Apple Development" -p | awk '
        /BEGIN CERTIFICATE/ { pem = "" } { pem = pem $0 "\n" }
        /END CERTIFICATE/ { command = "openssl x509 -noout -subject -nameopt multiline"; printf "%s", pem | command; close(command) }
    ' | sed -n 's/^ *organizationalUnitName *= //p' | sort -u)
    case $(printf '%s\n' "$teams" | grep -c .) in
        1) team="$teams" ;;
        0) echo "No Apple Development certificate. Sign in under Xcode > Settings > Accounts, and create one."; exit 1 ;;
        *) echo "Several teams. Run: sh scripts/setup.sh TEAMID, with one of:"; printf '%s\n' "$teams"; exit 1 ;;
    esac
fi
if [ -f Local.xcconfig ]; then
    echo "Local.xcconfig is already there; leaving it."
else
    echo "DEVELOPMENT_TEAM = $team" > Local.xcconfig
    echo "Wrote Local.xcconfig for team $team."
fi
xcodegen generate
