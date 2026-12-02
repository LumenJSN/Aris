// fix134 part 2, item 1: the environment printed and the keychain read are secret reads. Tokens and keys sit in the
// environment (OPENAI_API_KEY, AWS_SECRET_ACCESS_KEY…) and in the keychain, yet `printenv`, `env`, `ps eww`, `jq -n env`
// or `security find-generic-password -w` reached neither the Codex detector nor the gate as one. Now Codex running such a
// command on its own stops the turn, one a brain asks about goes to the user's card every time (never on a remembered yes,
// never at once), and Core 2 never runs one. Ordinary commands that only look like them (env with a command, ps aux,
// jq '.env', export FOO=bar) run as before.
import Foundation

func runFix134DumpsTests() {
    let home = "/Users/me", tools = "/Users/me/.local/bin/aris-tools", project = "/Users/me/Projects/app"
    func read(_ command: String) -> ArisRiskPolicy.SecretRead { ArisRiskPolicy.secretRead(command, tools: tools, home: home, cwd: project) }

    // Every command of the task, and the forms around them.
    let dumps = [
        "printenv", "printenv OPENAI_API_KEY", "/usr/bin/printenv", "env", "env -0", "/usr/bin/env", "env FOO=1", "command env", "nohup env",
        "sudo env", "timeout 5 env", "export -p", "export", "declare -x", "declare -p", "declare -px", "declare -p AWS_SECRET_ACCESS_KEY",
        "typeset -x", "typeset", "typeset AWS_SECRET_ACCESS_KEY", "readonly -p", "set",
        "jq -n env", "jq -n '$ENV'", "jq -n 'env.OPENAI_API_KEY'", "jq -n '$ENV | keys'", "jq -rn '$ENV.HOME'", "gojq -n env", "yq -n 'strenv(TOKEN)'",
        "python3 -c 'import os; print(os.environ)'", "python3 -c \"import os;print(os.getenv('OPENAI_API_KEY'))\"", "python -c 'import os; print(dict(os.environ))'",
        "node -p process.env", "node -e 'console.log(process.env)'", "node --print process.env",
        "ruby -e 'p ENV'", "ruby -e 'puts ENV.to_h'", "perl -e 'print %ENV'", "perl -le 'print $ENV{AWS_KEY}'", "perl -l0e 'print %ENV'",
        "perl -0777 -ne 'print $ENV{X}'", "php -r 'print_r(getenv());'",
        "php -r 'var_dump($_ENV);'", "lua -e 'print(os.getenv(\"HOME\"))'", "osascript -e 'system attribute \"OPENAI_API_KEY\"'",
        "osascript -e 'do shell script \"printenv\"'", "awk 'BEGIN { for (k in ENVIRON) print k, ENVIRON[k] }'", "bun -e process.env",
        "deno eval 'console.log(Deno.env.toObject())'", "sed -n '1e printenv' notes.txt",
        "ps eww", "ps -E", "ps -wwE -p 123", "ps auxe", "ps axeww", "ps -Ewwo pid,command", "COMMAND_MODE=legacy ps -e",
        "launchctl getenv OPENAI_API_KEY", "launchctl export", "launchctl print gui/501/com.example.job", "launchctl list com.example.job",
        "launchctl dumpstate", "launchctl procinfo 123",
        "security find-generic-password -s github -w", "security find-generic-password -ga me", "security find-internet-password -s github.com -g",
        "security -q find-generic-password -w -s x", "security find-key -t private", "security dump-keychain", "security dump-keychain -d login.keychain",
        "security export -k login.keychain -t privKeys -f pkcs12 -o /tmp/k.p12", "/usr/bin/security find-generic-password -w -s x",
        "cat ~/Library/Keychains/login.keychain-db", "ls ~/Library/Keychains", "ls -la /Users/me/Library/Keychains/",
        "sqlite3 ~/Library/Keychains/ABCD-1234/keychain-2.db .dump", "cp ~/Library/Keychains/login.keychain-db /tmp/k",
        "strings /Library/Keychains/System.keychain", "xxd ~/Library/Keychains/login.keychain-db | head",
        "npm run env", "yarn run env", "make -p", "make -pn -f /dev/null", "cmake -E environment",
        "bash -c printenv", "sh -c 'env | grep KEY'", "zsh -c 'export -p'", "eval printenv", "timeout 5 printenv", "printenv | grep -i key",
        "env | sort", "find . -maxdepth 0 -exec printenv \\;", "bash <<'EOF'\nprintenv\nEOF", "python3 - <<'EOF'\nimport os\nprint(os.environ)\nEOF",
        "/bin/zsh -lc printenv", "/bin/zsh -lc 'security find-generic-password -s x -w'", "env -S printenv", "sudo -u root printenv",
        "if true; then printenv; fi", "cd /tmp && env",
        // Review of part 2: BSD ps words (u is a flag there), a brace group, wrappers outside the grammars, python's yq.
        "ps auxwwe", "ps uxwwe", "ps axuE", "{ env; }", "caffeinate env", "arch -arm64 env", "xcrun env", "yq -n env", "yq e '$ENV' x.yml",
    ]
    for command in dumps {
        check(read(command) == .secret, "fix134 dumps: `\(command)` is a secret read")
    }
    // A jq program read from a file, a security line it can't read, launchctl running a command: can't be told.
    for command in ["jq -n -f prog.jq", "jq --from-file prog.jq data.json", "security -i", "security execute-with-privileges /bin/ls",
                    "launchctl asuser 501 ls"] {
        check(read(command) == .possible, "fix134 dumps: `\(command)` can't be told")
    }
    // What only looks like them runs as before.
    let ordinary = [
        "env NODE_ENV=production npm run build", "env -u DEBUG node server.js", "env -i PATH=/usr/bin ls", "export FOO=bar", "declare -x FOO=bar",
        "set -e", "set -o pipefail", "set -euo pipefail", "set -- a b", "ps aux", "ps -ef", "ps -A -o pid,comm", "ps -o pid,etime,command -p 123",
        "ps -axo pid,user,command", "jq '.env' package.json", "jq -r '.scripts.env' package.json", "jq '{env: .mode}' config.json",
        "jq --arg env prod '.[$env]' deploy.json", "jq -r '.environment' app.json", "launchctl list", "security list-keychains",
        "security find-certificate -a -p", "npm run build", "npm test", "make", "make -j8", "cmake --build build", "grep -rn process.env src",
        "rg getenv src", "git commit -m \"read process.env once\"", "git log --grep environ", "echo printenv", "printf '%s\\n' env",
        "cat .env.example", "node server.js", "python3 manage.py test", "swift build", "ls ~/Library/Caches",
        // Review of part 2: words that only mention an environment (a file, an option, a test's name).
        "conda env create -f environment.yml", "conda env list", "dotnet run --environment Production", "swift test --filter EnvironmentTests",
        "pip install django-environ", "docker build --build-arg ENV=dev .", "yq '.env' config.yml", "yq e '.a' env.yaml",
    ]
    for command in ordinary {
        check(read(command) == ArisRiskPolicy.SecretRead.none, "fix134 dumps: `\(command)` runs (no dump)")
    }
    // jq's filter is program text, never a file (`jq '.env' f` read a file named .env before); what it reads still is.
    check(read("jq . .env") == .secret && read("jq -r .token ~/.config/gh/hosts.yml") == .secret && read("jq --rawfile k ~/.ssh/id_rsa -n '$k'") == .secret
          && read("jq '.env' package.json") == ArisRiskPolicy.SecretRead.none && read("jq --arg env prod -n '$env'") == ArisRiskPolicy.SecretRead.none,
          "fix134 dumps: jq's filter and --arg are text; the files it reads are judged as files")
    // A program nothing is known of keeps the older rule for a word with spaces (possible), but no dump is read into it.
    check(read("gh pr create --body \"fix the environment check\"") != .secret, "fix134 dumps: a message mentioning the environment is no dump")
    check(ArisRiskPolicy.dumpsSecrets("bash -c 'printenv'", home: home) && ArisRiskPolicy.dumpsSecrets("python3 -c 'import os; os.environ'", home: home)
          && !ArisRiskPolicy.dumpsSecrets("cat ~/.ssh/id_rsa", home: home) && !ArisRiskPolicy.dumpsSecrets("env NODE_ENV=1 npm test", home: home),
          "fix134 dumps: dumpsSecrets names a dump inside what a line runs, and nothing else (a key file is a secret read, no dump)")

    fix134DumpsGate(tools: tools, home: home)
    fix134DumpsDriver(tools: tools, home: home, project: project)
    fix134DumpsAPIGate(tools: tools, home: home)
    fix134DumpsCore2(tools: tools, home: home)
}

/// The general gate: a dump asks (or stays never), whatever else rides along, and a yes to it is never kept.
private func fix134DumpsGate(tools: String, home: String) {
    func rate(_ command: String) -> ArisRisk { ArisRiskPolicy.risk(of: .shell(command), tools: tools, home: home) }
    func kept(_ command: String) -> Bool { ArisRiskPolicy.isRepeatable(.shell(command), tools: tools, home: home) }
    for command in ["printenv", "env", "export -p", "declare -p", "set", "ps eww", "ps -E", "jq -n env", "jq -n '$ENV'", "node -p process.env",
                    "python3 -c 'import os; print(os.environ)'", "cat ~/Library/Keychains/login.keychain-db", "ls ~/Library/Keychains",
                    "echo hi && printenv", "pwd; env", "date && ps eww", "npm run env", "awk 'BEGIN{print ENVIRON[\"HOME\"]}'"] {
        check(rate(command) == .confirm, "fix134 dumps gate: `\(command)` asks on the user's card")
        check(!kept(command), "fix134 dumps gate: a yes to `\(command)` is never kept")
    }
    for command in ["security find-generic-password -s github -w", "security dump-keychain", "launchctl getenv OPENAI_API_KEY",
                    "security find-internet-password -g -s x", "printenv && security find-generic-password -w -s x"] {
        check(rate(command) == .never, "fix134 dumps gate: `\(command)` stays never")
    }
    // A line that can't be read but plainly names a dump: asked, never kept (review of part 2). Inline code that names
    // none is still kept after a yes, as before.
    for command in ["echo \"$(env)\"", "x=$(printenv); echo ok", "(env)", "echo `printenv`", "python3 -c \"import os; os.system('env')\" ; true"] {
        check(rate(command) == .confirm && !kept(command), "fix134 dumps gate: `\(command)` asks and isn't kept")
    }
    check(kept("python3 -c 'print(1)'") && kept("node -e 'console.log(1)'"), "fix134 dumps gate: inline code that names no dump is kept as before")
    // A key file read the gate already asked about: never kept now either.
    check(rate("cat ~/.ssh/config") == .confirm && !kept("cat ~/.ssh/config"), "fix134 dumps gate: a secret file's read asks and isn't kept")
    // Unchanged: what reads nothing secret runs, and a yes to a plain command is kept.
    check(rate("echo hello") == .auto && rate("ps aux") == .auto && rate("ls -la") == .auto && rate("env FOO=1 ls") == .confirm,
          "fix134 dumps gate: echo, ps aux and ls run at once as before; env with a command asks as before")
    check(kept("npm test") && kept("swift build") && kept("ps aux"), "fix134 dumps gate: a yes to an ordinary command is kept as before")
    // An aris-tools call keeps its own rules: its words are text (a note about printenv), not a command.
    check(rate("\(tools) remember printenv 쓰는 법") == rate("\(tools) remember 쓰는 법")
          && kept("\(tools) remember 'id_rsa는 키 파일'") == kept("\(tools) remember '키 파일'"),
          "fix134 dumps gate: an aris-tools call's words are its own (a fact mentioning printenv or id_rsa)")
}

/// Codex: run on its own, the turn stops; asked, a card every time (the yes never kept).
private func fix134DumpsDriver(tools: String, home: String, project: String) {
    func started(_ command: String, id: String) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["method": "item/started", "params": ["item": ["type": "commandExecution", "id": id, "command": command, "cwd": project]]]), as: UTF8.self)
    }
    func approval(_ command: String, id: Int) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: ["id": id, "method": "item/commandExecution/requestApproval",
                                                                       "params": ["command": command, "cwd": project]]), as: UTF8.self)
    }
    func stop(_ events: [ArisBrainEvent]) -> String? { events.compactMap { if case .abort(let line) = $0 { return line }; return nil }.first }
    func card(_ events: [ArisBrainEvent]) -> ArisConfirmation? { events.compactMap { if case .confirm(let card) = $0 { return card }; return nil }.first }
    func allowed(_ events: [ArisBrainEvent]) -> Bool {
        events.contains { event in
            guard case .send(let data) = event, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
            return ((object["result"] as? [String: Any])?["decision"] as? String) == "accept"
        }
    }
    for (index, command) in ["/bin/zsh -lc printenv", "/bin/zsh -lc env", "/bin/zsh -lc 'ps eww'", "/bin/zsh -lc 'jq -n env'",
                             "/bin/zsh -lc 'security find-generic-password -s github -w'", "/bin/zsh -lc 'node -p process.env'",
                             "/bin/zsh -lc 'cat ~/Library/Keychains/login.keychain-db'", "/bin/zsh -lc 'launchctl getenv OPENAI_API_KEY'"].enumerated() {
        ArisCodexDriver.secretSeen = false
        let codex = ArisCodexDriver(model: "m", tools: tools, instructions: "i", home: home)
        check(stop(codex.read(started(command, id: "d\(index)"))) == ArisCodexDriver.secretStop, "fix134 dumps driver: Codex running `\(command)` on its own stops the turn")
    }
    ArisCodexDriver.secretSeen = false
    let codex = ArisCodexDriver(model: "m", tools: tools, instructions: "i", home: home)
    guard let first = card(codex.read(approval("/bin/zsh -lc printenv", id: 1))) else { return check(false, "fix134 dumps driver: an asked printenv shows a card") }
    check(first.detail.contains("printenv"), "fix134 dumps driver: the card names the command")
    _ = codex.decide(first.id, allow: true)
    let again = codex.read(approval("/bin/zsh -lc printenv", id: 2))
    check(card(again) != nil && !allowed(again), "fix134 dumps driver: asked again after a yes, printenv shows a card again (never remembered)")
    // A plain command's yes is still kept, in a turn that took in nothing from outside (a fresh driver: printenv's output
    // made the turn above outside text, which keeps no yes).
    let fresh = ArisCodexDriver(model: "m", tools: tools, instructions: "i", home: home)
    guard let plain = card(fresh.read(approval("/bin/zsh -lc 'mkdir -p /Users/me/Projects/app/build'", id: 3))) else {
        return check(false, "fix134 dumps driver: mkdir in the project asks")
    }
    _ = fresh.decide(plain.id, allow: true)
    check(allowed(fresh.read(approval("/bin/zsh -lc 'mkdir -p /Users/me/Projects/app/build'", id: 4))), "fix134 dumps driver: a yes to mkdir is kept as before")
    ArisCodexDriver.secretSeen = false
}

/// The API brain's gate: the same card every time.
private func fix134DumpsAPIGate(tools: String, home: String) {
    let gate = ArisAPIGate(tools: tools, home: home)
    gate.startTurn()
    guard case .ask(let first, _, let remember, _) = gate.judge("printenv") else { return check(false, "fix134 dumps api: printenv asks") }
    check(remember == nil, "fix134 dumps api: no key to keep a yes under")
    gate.answered(first.id, allow: true)
    guard case .ask = gate.judge("printenv") else { return check(false, "fix134 dumps api: printenv asks again after a yes") }
    check(true, "fix134 dumps api: printenv asks again after a yes")
    guard case .deny = gate.judge("security find-generic-password -w -s x") else { return check(false, "fix134 dumps api: a keychain read is refused") }
    check(true, "fix134 dumps api: a keychain read is refused")
}

/// Core 2 (off by default): a dump is never run (its child's environment carries Aris's own pass).
private func fix134DumpsCore2(tools: String, home: String) {
    for command in ["printenv", "env", "export -p", "set", "ps -E", "ps auxwwe", "jq -r env /dev/null", "bash -c printenv", "security find-generic-password -w -s x"] {
        check(ArisCore2.shellEffect(command, tools: tools, home: home) == .never, "fix134 dumps core2: `\(command)` is never run")
    }
    check(ArisCore2.shellEffect("ls -la", tools: tools, home: home) == .observe && ArisCore2.shellEffect("ps -A", tools: tools, home: home) == .observe,
          "fix134 dumps core2: ls and ps -A still only look")
}
