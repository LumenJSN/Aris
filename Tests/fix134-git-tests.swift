// fix134, last review round (1.3.4): git in Codex's secret detector.
// (1) HIGH: git takes any unambiguous prefix of a long option, so `--upload-pa=…` was --upload-pack and `--conf=…` was
//     clone's --config while the detector matched only full spellings. Now a long option after the subcommand is
//     unsure unless its full spelling is on gitSafeLongOptions (or a text option, or --file).
// (2) git credential (fill prints a stored password), its helpers, and git config's listings (a remote URL can hold a
//     token) are secret reads; git's input is data only to its data subcommands.
// (3) Short options that run a program: -x (rebase, difftool) and -O (grep), alone, attached or in a cluster.
import Foundation

func runFix134GitTests() {
    let home = "/Users/me", tools = "/Users/me/.local/bin/aris-tools"
    func read(_ command: String) -> ArisRiskPolicy.SecretRead {
        ArisRiskPolicy.secretRead(command, tools: tools, home: home, cwd: "/Users/me/Projects/app")
    }

    // (1) Abbreviated long options that run a program or carry config can't be told; the full spellings still can't.
    let abbreviated = ["git fetch --upload-pa=./evil origin", "git fetch --upload-p ./evil origin", "git ls-remote --upl=./evil origin",
                       "git push --rec=./evil origin", "git push --receive-p=./evil origin", "git clone --conf=core.sshCommand=./evil https://x.test/r.git",
                       "git clone --con core.fsmonitor=./evil https://x.test/r.git", "git clone --templ=/tmp/hooks https://x.test/r.git",
                       "git rebase --exe 'make test' main", "git rebase --ex=./evil main", "git grep --open-files=less foo",
                       "git difftool --extc=./evil", "git difftool --extcmd=./evil", "git fetch --upload-pack=./evil origin",
                       "git log --onel"]
    for command in abbreviated {
        check(read(command) == .possible, "fix134 git: `\(command)`: a long option not spelled in full from the safe list can't be told")
    }
    // A secret the run option's value names is still found.
    check(read("git rebase --exec 'cat ~/.ssh/id_rsa' main") == .secret, "fix134 git: rebase --exec's line is still read for a secret")
    // Long options on the safe list, text options and anything after `--` run.
    let plain = ["git log --oneline -10", "git status --short --branch", "git diff --name-only --cached", "git log --since=\"2 weeks ago\" --oneline",
                 "git rev-parse --abbrev-ref HEAD", "git log --format=\"%h %s\" --graph --all", "git push --force-with-lease origin main",
                 "git log --grep \"fix bug\" --oneline", "git log --pretty=format:'%h %an' -5", "git checkout -- file.txt",
                 "git log -- --upload-pa=x", "git diff --cached -- . ':(exclude)Package.resolved'", "git show HEAD --stat",
                 "git rev-parse --show-toplevel", "git commit --amend --no-edit", "git fetch --prune --tags origin", "git ls-files --others --exclude-standard",
                 "git blame --porcelain -L 1,20 README.md", "git config user.name"]
    for command in plain {
        check(read(command) == ArisRiskPolicy.SecretRead.none, "fix134 git: `\(command)` runs")
    }

    // (2) Stored passwords and tokens.
    let secrets = ["git credential fill", "printf 'protocol=https\\nhost=github.com\\n' | git credential fill", "git credential-osxkeychain get",
                   "git credential-store get", "git-credential-osxkeychain get", "/usr/local/libexec/git-core/git-credential-store get",
                   "git -C repo credential fill", "git config --list", "git config -l", "git config --global --list", "git config --li",
                   "git config --get-regexp remote", "git config --get-r remote", "git config --get-urlmatch http https://x.test",
                   "git config list", "git config get --regexp 'remote.*'", "git config get --url=https://x.test http.extraHeader",
                   "git --no-pager config --list --show-origin"]
    for command in secrets {
        check(read(command) == .secret, "fix134 git: `\(command)` prints stored passwords or tokens: a secret read")
    }
    for command in ["git credential fill", "git config --list", "git-credential-osxkeychain get"] {
        check(ArisRiskPolicy.asksEveryTime(command, tools: tools, home: home), "fix134 git: `\(command)` always asks on the card")
    }
    check(!ArisRiskPolicy.asksEveryTime("git status", tools: tools, home: home), "fix134 git: git status needs no card")
    // git's input is data only to its data subcommands.
    check(read("echo \"msg\" | git commit -F -") == ArisRiskPolicy.SecretRead.none, "fix134 git: input to a data subcommand (commit -F -) runs")
    check(read("cat fix.patch | git apply") == ArisRiskPolicy.SecretRead.none, "fix134 git: input to git apply runs")
    check(read("echo hi | git hash-object -w") == .possible, "fix134 git: input to a subcommand that isn't a data one can't be told")

    // (3) -x and -O, alone, with the value attached, or in a cluster, in data and other subcommands.
    let shortRuns = ["git rebase -x 'make test' main", "git rebase -x'make test' main", "git rebase -xmake main", "git rebase -ix 'make test' main",
                     "git difftool -x ./evil", "git difftool -x./evil", "git difftool -y -x ./evil", "git grep -O foo", "git grep -Oless foo",
                     "git grep -nO foo", "git grep -eOless foo", "git grep -mO foo", "git rebase -Sx main", "git grep -ex foo"]
    for command in shortRuns {
        check(read(command) == .possible, "fix134 git: `\(command)`: a short option that runs a program can't be told")
    }
    check(read("git rebase -x 'cat ~/.ssh/id_rsa' main") == .secret, "fix134 git: rebase -x's line is still read for a secret")
    // Short options without x or O run. (A cluster that starts with a value letter is no exception, above: -eO…, -mO…,
    // and even `git grep -ex`, which stops once more, fail closed.)
    for command in ["git commit -m \"fix\"", "git log -10", "git commit -am \"fix: the x and O keys\"", "git log -Sfoo", "git status -sb"] {
        check(read(command) == ArisRiskPolicy.SecretRead.none, "fix134 git: `\(command)` runs (no -x or -O)")
    }
}
