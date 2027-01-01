import Foundation

/// What an agent is told about building in here, kept in the file it reads its own standing instructions from.
/// Only the part between the two marks is EXCode's; the rest of the file is the user's.
enum XcodeGuide {
    static let begin = "<!-- EXCode:begin -->"
    static let end = "<!-- EXCode:end -->"

    static let text = #"""
    ## Building in EXCode

    You are running inside EXCode, an IDE on an iPad or iPhone. This is a macOS container with a port of Xcode's
    command-line tools. It is not a full Mac.

    Run these from the project's folder. EXCode picks the scheme, team and signing, and does the work:

    - `build`: builds and signs the Xcode project. Use this to check that your changes compile.
    - `iinstall`: installs the last build on this device and opens it.
    - `binstall`: builds, installs and opens.
    - `ipa`: packages an unsigned .ipa, saved in EXCode's Ipas folder.

    A build can take several minutes, so give the command a long timeout. Ask the user before `iinstall` or
    `binstall`, as they open the app over what they are doing.

    - There is no Xcode app, no Simulator and no `devicectl`. Don't use `simctl`, `devicectl` or `open -a`.
    - Only Xcode projects and workspaces for iOS build here.
    - With the `swift` command, add `--disable-sandbox`, for example `swift package --disable-sandbox resolve`.
    """#

    /// A script that puts the current instructions into the file, in place of any from before.
    static func script(for file: String) -> String {
        """
        file="$HOME/\(file)"
        mkdir -p "$(dirname "$file")"
        touch "$file"
        rest="$(awk -v begin='\(begin)' -v end='\(end)' '
          $0 == begin { inside = 1 }
          inside { held = held $0 "\\n"; if ($0 == end) { inside = 0; held = "" }; next }
          { print }
          END { printf "%s", held }' "$file")" || exit 1
        if [ -n "$rest" ]; then printf '%s\\n' "$rest" > "$file"; else : > "$file"; fi
        cat >> "$file" <<'EXCODE'
        \(begin)
        \(text)
        \(end)
        EXCODE

        """
    }
}
