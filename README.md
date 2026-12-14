# gh-pass

Use [GitHub CLI](https://cli.github.com/) with a token stored in
[Proton Pass](https://proton.me/pass). The `gh.sh` wrapper reads a reference
to the token, asks Proton Pass to resolve it, and runs `gh` with the resulting
environment. You can also use the wrapper for Git over HTTPS.

```zsh
gh.sh pr list
gh.sh repo view cli/cli
```

The wrapper is a single Zsh script. You can use one configuration across
projects or approve different settings for individual directories.

## Install on macOS

### 1. Check the prerequisites

- A Mac with Zsh 5.9 or newer at `/bin/zsh`. Directory approval also uses
  `/usr/bin/openssl`. Check your shell with `/bin/zsh --version`.
- A GitHub account and a [personal access token](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/managing-your-personal-access-tokens)
  with the permissions needed for your work.
- For vault access, install `pass-cli` and use a
  [Proton Pass plan that includes the CLI](https://proton.me/support/proton-pass-plans-explained).
  Proton lists this as a paid feature. The desktop app alone does not provide the command.
- Git if you want to use the optional HTTPS credential helper.

If you use [Homebrew](https://brew.sh/), run the command for each tool you need.

```zsh
brew install gh
brew install protonpass/tap/pass-cli
```

You can also use the official [GitHub CLI downloads](https://cli.github.com/)
and [Proton Pass CLI installation instructions](https://developer.proton.me/pass-cli/guides/install).
Choose the build for your Mac, either Apple silicon or Intel.

Open Terminal and check that both commands are available.

```zsh
gh --version
pass-cli --version
```

### 2. Install the wrapper

Open [gh.sh](gh.sh) and choose **Download raw file**, or download this
repository using **Code → Download ZIP** and extract it. Review the script
before installing it. In Terminal, type `cd` followed by a space, drag the
folder containing `gh.sh` into the window, and press Return.

The following commands install the wrapper for your user account. The
`install` command replaces any existing copy at the destination.

```zsh
mkdir -p "$HOME/.local/bin"
install -m 755 ./gh.sh "$HOME/.local/bin/gh.sh"
export PATH="$HOME/.local/bin:$PATH"
gh.sh --gh-pass-help
```

If the directory is not already on your `PATH`, add the `export PATH` line
once to `~/.zshrc` so new Terminal windows can find the wrapper. You can also
invoke `"$HOME/.local/bin/gh.sh"` directly.

### 3. Store the token in Proton Pass

Sign in to the CLI if needed.

```zsh
pass-cli login
```

Create a dedicated **Login** item in Proton Pass. Store your GitHub personal
access token in that item's **Password** field. Keep your GitHub account
password in its own item.

A [secret reference](https://protonpass.github.io/pass-cli/commands/contents/secret-references/)
has the form `pass://vault/item/field`. For the examples below, the vault is
named `ExampleVault` and the item is named `GitHub-CLI`. Substitute your own
names or IDs. If you use a custom field, replace `password` with its field name.

### 4. Configure the wrapper

Create the configuration file without overwriting an existing one.

```zsh
(
  umask 077
  mkdir -p "$HOME/.config/gh-pass"
  touch "$HOME/.config/gh-pass/config.env"
)
```

Open `~/.config/gh-pass/config.env` in a plain-text editor and set
`GH_TOKEN` to the reference. Keep the token itself in Proton Pass.

```dotenv
GH_TOKEN=pass://ExampleVault/GitHub-CLI/password
```

### 5. Verify the installation

Run these checks from your home directory. The first shows the selected
configuration without reading the vault. Look for `execution mode: pass-cli`
and check that `GH_TOKEN` comes from your config file. The second makes an
authenticated, read-only [GitHub API request](https://cli.github.com/manual/gh_api)
and suppresses the account details.

```zsh
cd "$HOME"
gh.sh --gh-pass-doctor
gh.sh api user --hostname github.com --silent && echo "GitHub authentication succeeded"
```

**Keep diagnostic output private.** The doctor redacts plaintext tokens, but
paths, account names in paths, repository names, and secret references can
still identify you. Inspect output before including it in a bug report.

## Everyday use

Run the same arguments you would pass to `gh`. For example, in a GitHub
repository you can run `gh.sh issue list` or `gh.sh pr status`.

If you prefer typing `gh`, add `alias gh=gh.sh` to `~/.zshrc` after the
`PATH` line. The alias applies to interactive shells. Git uses its own
credential helper configuration.

### Git over HTTPS

This step is optional. SSH remotes use SSH authentication.

Run the installed wrapper to generate a helper entry for its absolute path.

```zsh
gh.sh --gh-pass-print-gitconfig
```

Review the output and merge the GitHub.com section into `~/.gitconfig`.
Check for an existing section for that host first. Keep the empty
`helper =` line if you want to clear earlier helpers for that host.
The generated path is specific to your computer and may contain your username.

Git will call `gh.sh --gh-pass-git-credential`, which forwards the request
to `gh auth git-credential`. The process starting Git must be able to find
`pass-cli` and the real `gh`. A graphical Git client may have a different
`PATH` from Terminal. Leave `GH_PASS_MASK_OUTPUT` unset for credential lookups.

If a configuration error blocks a lookup, the wrapper sends
[Git's `quit=true` response](https://git-scm.com/docs/gitcredentials#_custom_helpers)
to prevent another helper or a prompt from selecting a different account.

### Directory settings and approval

A `.gh-pass.env` file applies in its directory and descendants. For example,
a project can select a default repository.

```dotenv
GH_REPO=example-org/example-project
```

Keep these files out of version control. For a personal setting in a Git
repository, add `.gh-pass.env` to that repository's `.git/info/exclude`
before creating the file.

**Read the entire file before approving it.** From the directory containing
the file, run the following commands.

```zsh
gh.sh --gh-pass-trust
gh.sh --gh-pass-doctor
```

Approval covers one regular file at its physical path with its exact contents.
Every discovered file needs its own approval. A copy at a different path or
a changed file requires review again. Directory files cannot be symlinks.
The wrapper stores SHA-256 fingerprints under `~/.config/gh-pass/trusted/`.

Use `gh.sh --gh-pass-untrust` to revoke approval. Both trust commands accept
an optional directory. An unapproved file blocks execution even when a shell
token is set. To stop using the file, move it out of the search path or rename it.

### GitHub Enterprise Server

Use a separate item for your enterprise token. Set these values in your
global config or in an approved directory file, replacing the example host
and reference. For Git over HTTPS, use the enterprise section in the
generated Git config and substitute your host.

```dotenv
GH_HOST=github.example.com
GH_ENTERPRISE_TOKEN=pass://ExampleVault/Enterprise-CLI/password
```

## Configuration reference

The wrapper reads literal `KEY=value` or `export KEY=value` lines. Single
and double quotes around values are optional. Blank lines and lines starting
with `#` are ignored. Shell expressions are never evaluated.

### Precedence

Later layers override earlier ones.

1. `~/.config/gh-pass/config.env`, or the file selected by `GH_PASS_GLOBAL_ENV_FILE`
2. Approved `.gh-pass.env` files from the filesystem root to the working directory
3. The extra file selected by `GH_PASS_ENV_FILE`
4. Nonempty `GITHUB_TOKEN` and `GITHUB_ENTERPRISE_TOKEN` shell variables
5. Nonempty `GH_TOKEN`, `GH_ENTERPRISE_TOKEN`, `GH_HOST`, and `GH_REPO` shell variables
6. Nonempty `GH_PASS_*` environment variables from the table below

| Setting | Alternate name | Wrapper alias |
| --- | --- | --- |
| `GH_TOKEN` | `GITHUB_TOKEN` | `GH_PASS_TOKEN_REF` |
| `GH_ENTERPRISE_TOKEN` | `GITHUB_ENTERPRISE_TOKEN` | `GH_PASS_ENTERPRISE_TOKEN_REF` |
| `GH_HOST` | | `GH_PASS_HOST` |
| `GH_REPO` | | `GH_PASS_REPO` |

Directory files accept only the GitHub settings and aliases in this table.
Within one file, the last assignment to any spelling of a setting wins.
A shell `GITHUB_TOKEN` overrides a file's `GH_TOKEN`. If both are set in the
shell, `GH_TOKEN` wins. The selected tokens reach the child process as
`GH_TOKEN` and `GH_ENTERPRISE_TOKEN`.

Global and explicitly selected files also accept other
[GitHub CLI settings](https://cli.github.com/manual/gh_help_environment)
such as `GH_PAGER`. Their shell values win even when empty. Keys outside
`GH_*` and `GITHUB_*` are ignored. The wrapper manages `GH_PATH` itself.
Keep the shell-only controls below out of configuration files.

The default global file is optional. Explicitly selected files must exist.
Unreadable or malformed files, empty token assignments, and disallowed
settings stop execution before authentication.

### Shell-only controls

| Variable | Effect |
| --- | --- |
| `GH_PASS_GLOBAL_ENV_FILE` | Replace the default global file. |
| `GH_PASS_ENV_FILE` | Load an extra file after directory settings. |
| `GH_PASS_GH_BIN` | Select a specific executable for the real GitHub CLI. |
| `GH_PASS_MASK_OUTPUT=1` | Keep Proton Pass output masking enabled. |

For a one-off override, use a reference in the current command.

```zsh
GH_PASS_TOKEN_REF='pass://ExampleVault/Other-CLI/password' gh.sh pr list
```

### How credentials are handled

The wrapper exports the selected settings and uses
[`pass-cli run`](https://protonpass.github.io/pass-cli/commands/contents/run/)
when a selected value starts with `pass://`. Otherwise it runs `gh` directly.
It creates no temporary environment file and never puts configured tokens
in command-line arguments. Proton Pass checks the entire inherited environment,
so keep unrelated secret references out of that environment.

Output masking is disabled by default because Git needs the original
credential. Commands such as `gh.sh auth token` can print the actual token.
Avoid running them in shared terminals or logs.

## Upgrading from v0.1.0

Update the installed copy using step 2 above. If your Git helper starts
with `!gh.sh`, Git searches `PATH`. Run `whence -p gh.sh` in Zsh to check
which copy your shell finds. If the installed path changed, regenerate
the Git helper entry.

Review and approve each existing `.gh-pass.env` before using it. Move
options such as `GH_PAGER` into your global config or shell. See
[directory settings and approval](#directory-settings-and-approval).

## Troubleshooting

- **Command not found** — Run `whence -p gh.sh gh pass-cli` in Zsh.
  If you have multiple copies of `gh`, set `GH_PASS_GH_BIN` to the full path
  of the real executable. The wrapper skips links to itself.
- **Wrong account or repository** — Check `gh.sh --gh-pass-doctor` for
  inherited shell overrides and directory settings. Use
  `gh.sh --gh-pass-print-example-config` for another example.
- **Proton Pass rejects the session** — Run `pass-cli info` privately.
  Sign in with `pass-cli login` if needed. If the CLI reports a directory
  permissions error, verify the [session directory](https://protonpass.github.io/pass-cli/get-started/configuration/)
  it names before following its owner-only permission instructions.
- **Git prompts for a password** — Check your remote uses HTTPS, the
  generated helper matches the host, and Git can find both CLI programs.

## Testing

From a source checkout, run the same offline checks as the macOS CI job.

```zsh
/bin/zsh -n gh.sh
python3 -B -m unittest discover -s tests -v
```

The suite uses Python 3.9 or newer, Git, temporary home directories, and
stand-ins for the CLI programs. It exercises Git's credential protocol with
synthetic data. It needs no GitHub account or Proton Pass session.

## License

[MIT](LICENSE)
