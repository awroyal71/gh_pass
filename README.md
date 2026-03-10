# gh.sh

`gh.sh` is a macOS-focused Zsh wrapper for the GitHub CLI that injects authentication from [Proton Pass secret references](https://protonpass.github.io/pass-cli/commands/contents/secret-references/).

It is intended to fill the same role that the [1Password GitHub shell plugin](https://developer.1password.com/docs/cli/shell-plugins/github) fills for `gh`, but without depending on `op`.

## What it does

- Runs the real `gh` binary with `GH_TOKEN`, `GH_ENTERPRISE_TOKEN`, `GH_HOST`, and `GH_REPO` sourced from Proton Pass secret references.
- Supports layered configuration:
  - global defaults
  - directory-specific overrides
  - session-specific overrides
- Can act as a Git credential helper by proxying `gh auth git-credential`.
- Falls back to direct `gh` execution when you are not using any `pass://` references.
- Includes built-in diagnostics and config snippet generators.

## Why a wrapper instead of storing credentials in `gh`?

GitHub CLI already supports authentication via environment variables such as `GH_TOKEN`, `GH_ENTERPRISE_TOKEN`, and `GH_HOST`. This wrapper uses that contract and resolves those values from Proton Pass at execution time.

That gives you a few advantages:

- credentials stay in Proton Pass instead of in GitHub CLI's own auth store
- repo-specific or host-specific overrides are easy to express with `.gh-pass.env`
- Git credential helper mode can use the same auth source as normal `gh` commands

## Requirements

- macOS
- `zsh`
- [GitHub CLI (`gh`)](https://cli.github.com/)
- [Proton Pass CLI (`pass-cli`)](https://protonpass.github.io/pass-cli/)
- An authenticated Proton Pass CLI session if you are using `pass://` references

The script has been written for macOS paths and shell behavior, but most of it is otherwise portable to any environment with Zsh.

## Quick start

1. Make sure `gh` and `pass-cli` are installed and on your `PATH`.
2. Create a config file at `~/.config/gh-pass/config.env`.
3. Put your Proton Pass reference in `GH_TOKEN` or `GH_ENTERPRISE_TOKEN`.
4. Run `gh.sh` instead of `gh`, or place it on your `PATH` as `gh`.

Example global config:

```dotenv
# ~/.config/gh-pass/config.env
GH_TOKEN=pass://Personal/GitHub/token
GH_HOST=github.com
```

Then run:

```zsh
gh.sh auth status
gh.sh repo view cli/cli
```

## Installation

### Option 1: Call the script directly

Use the script by absolute path:

```zsh
/location/of/script/gh.sh issue list
```

This is the least surprising setup because the real `gh` binary remains untouched.

### Option 2: Alias `gh` to the wrapper

Add this to your shell config:

```zsh
alias gh='/location/of/script/gh.sh'
```

This is convenient for interactive use and avoids changing your `PATH`.

### Option 3: Put the wrapper on your `PATH` as `gh`

If you rename or symlink the wrapper to `gh`, the wrapper may resolve itself when it tries to locate the real GitHub CLI binary.

In that case, set:

```zsh
export GH_PASS_GH_BIN=/opt/homebrew/bin/gh
```

Point `GH_PASS_GH_BIN` at the real GitHub CLI binary installed on your machine.

## Configuration

### Supported values

The wrapper reads variables that start with `GH_` or `GITHUB_` from config files and environment overrides.

The most important ones are:

- `GH_TOKEN`
- `GITHUB_TOKEN`
- `GH_ENTERPRISE_TOKEN`
- `GITHUB_ENTERPRISE_TOKEN`
- `GH_HOST`
- `GH_REPO`

Wrapper-specific aliases are also supported:

| Wrapper variable | Maps to | Use |
| --- | --- | --- |
| `GH_PASS_TOKEN_REF` | `GH_TOKEN` | Session-specific GitHub.com token reference |
| `GH_PASS_ENTERPRISE_TOKEN_REF` | `GH_ENTERPRISE_TOKEN` | Session-specific GHES token reference |
| `GH_PASS_HOST` | `GH_HOST` | Session-specific hostname override |
| `GH_PASS_REPO` | `GH_REPO` | Session-specific repo override |
| `GH_PASS_ENV_FILE` | n/a | Extra env file that loads after discovered config files |
| `GH_PASS_GLOBAL_ENV_FILE` | n/a | Alternate global config file path |
| `GH_PASS_GH_BIN` | n/a | Full path to the real `gh` binary |
| `GH_PASS_MASK_OUTPUT=1` | n/a | Re-enable Proton Pass output masking |

### Configuration precedence

From lowest precedence to highest precedence:

1. `~/.config/gh-pass/config.env`
2. Any `.gh-pass.env` files found from the filesystem root down to the current working directory
3. `GH_PASS_ENV_FILE`, if set
4. Standard `GH_*` / `GITHUB_*` variables in the current shell
5. Wrapper-specific `GH_PASS_*` variables in the current shell

Practical effect:

- a repo-local `.gh-pass.env` overrides your global defaults
- a one-off shell export overrides both
- `GH_PASS_*` wins over the equivalent `GH_*` variable

### Config file format

The parser accepts:

- `KEY=value`
- `export KEY=value`
- single-quoted values
- double-quoted values
- blank lines
- comment lines beginning with `#`

Example:

```dotenv
# ~/.config/gh-pass/config.env
GH_TOKEN=pass://Personal/GitHub/token
GH_HOST=github.com
```

Directory-specific override:

```dotenv
# /path/to/work/.gh-pass.env
GH_HOST=github.example.com
GH_ENTERPRISE_TOKEN=pass://Work/GitHub Enterprise/token
```

Only variables beginning with `GH_` or `GITHUB_` are loaded from env files.

## Examples

### One-off session override

```zsh
GH_PASS_TOKEN_REF='pass://Work/GitHub/token' \
gh.sh auth status
```

### GitHub Enterprise Server

```zsh
GH_PASS_HOST='github.example.com' \
GH_PASS_ENTERPRISE_TOKEN_REF='pass://Work/GitHub Enterprise/token' \
gh.sh repo list my-org
```

### Repository-specific defaults

Put this in a repo or parent directory:

```dotenv
# .gh-pass.env
GH_REPO=octo-org/internal-repo
GH_HOST=github.example.com
GH_ENTERPRISE_TOKEN=pass://Work/GitHub Enterprise/token
```

Then inside that directory:

```zsh
gh.sh pr list
```

## Git credential helper mode

The wrapper can proxy `gh auth git-credential`, which lets Git fetch credentials through the same Proton Pass-backed flow.

To print the exact config snippet for your local path:

```zsh
gh.sh --gh-pass-print-gitconfig
```

Typical `.gitconfig` entry:

```ini
[credential "https://github.com"]
        helper =
        helper = !gh.sh --gh-pass-git-credential
```

Why the blank `helper =` line?

- it clears previously configured credential helpers for that URL scope
- it matches the pattern used by the 1Password plugin setup

For GitHub Enterprise Server, scope the section to your GHES host:

```ini
[credential "https://github.example.com"]
        helper =
        helper = !gh.sh --gh-pass-git-credential
```

Notes:

- Leave output masking disabled for credential-helper usage. The default is correct.
- If you set `GH_PASS_MASK_OUTPUT=1`, the helper output may be masked and Git auth can fail.
- The helper reads the same config and override layers as normal `gh` execution.

## Built-in helper commands

The wrapper includes a few utility modes:

```zsh
gh.sh --gh-pass-help
gh.sh --gh-pass-doctor
gh.sh --gh-pass-print-example-config
gh.sh --gh-pass-print-gitconfig
```

### `--gh-pass-doctor`

Prints:

- the resolved `gh` binary
- whether the current invocation will use `pass-cli` or direct `gh`
- the env files that were loaded
- the effective values and their sources

Sensitive plain-text token values are redacted in doctor output.

## How secret resolution works

The wrapper only calls `pass-cli run` when at least one effective value begins with `pass://`.

That means:

- if you are using Proton Pass secret references, `pass-cli` is required
- if you are using plain `GH_TOKEN` values from your shell, the wrapper runs `gh` directly
- plain shell token overrides are passed directly to `gh` and are not written to the wrapper's temporary env file

When Proton Pass is used, the wrapper writes an ephemeral env file for `pass-cli run --env-file ...` and removes it on exit.

## Security notes

- The wrapper defaults to `pass-cli run --no-masking`.
- That choice is intentional because `gh auth token` and `gh auth git-credential` need raw token output.
- If you re-enable masking with `GH_PASS_MASK_OUTPUT=1`, some `gh` flows can stop working correctly.
- A plain shell token override such as `GH_TOKEN=...` is treated as sensitive and is not copied into the temporary env file.
- This repository does not manage your Proton Pass session. If `pass-cli` is logged out or broken, auth resolution will fail.

## Troubleshooting

### `could not find the real gh executable`

The wrapper could not find the actual GitHub CLI binary.

Fix:

```zsh
export GH_PASS_GH_BIN=/opt/homebrew/bin/gh
```

Adjust the path if your `gh` binary lives elsewhere.

### `pass-cli is required when using Proton Pass secret references`

Either:

- `pass-cli` is not installed
- `pass-cli` is not on your `PATH`
- you are using a `pass://` reference but expected a direct `gh` run

### Proton Pass says you need to log in

Authenticate `pass-cli` first:

```zsh
pass-cli login
```

Then rerun the wrapper command.

### Git credential helper auth fails

Check the following:

- `GH_PASS_MASK_OUTPUT` is unset
- your `.gitconfig` helper line points to the wrapper path you expect
- the host section matches the URL Git is using
- `pass-cli` is logged in
- `gh.sh --gh-pass-git-credential --help` works without wrapper errors

### The wrong host or repo is being targeted

Run:

```zsh
gh.sh --gh-pass-doctor
```

Then verify which values are winning and from which file or environment variable they came.

## Related docs

- [Proton Pass CLI secret references](https://protonpass.github.io/pass-cli/commands/contents/secret-references/)
- [GitHub CLI environment variables](https://cli.github.com/manual/gh_help_environment)
- [1Password GitHub shell plugin](https://developer.1password.com/docs/cli/shell-plugins/github)

## License

This project is licensed under the MIT License. See [LICENSE](LICENSE).
