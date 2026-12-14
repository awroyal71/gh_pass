"""Offline integration tests. No shell profiles, user Git config or vault required."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(os.environ.get("GH_PASS_TEST_SCRIPT", Path(__file__).resolve().parents[1] / "gh.sh"))

# Record what actually reaches each process. Only the stand-in for gh consumes stdin.
PROBE = r'''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path

args = sys.argv[1:]
env = dict(os.environ)
if Path(sys.argv[0]).name == "pass-cli":
    Path(env["MOCK_PASS_LOG"]).write_text(json.dumps(dict(args=args, env=env)))
    if "MOCK_PASS_EXIT" in env:
        sys.exit(int(env["MOCK_PASS_EXIT"]))
    for key, value in env.items():
        if value.startswith("pass://"):
            os.environ[key] = value.replace("pass://", "resolved:", 1)
    command = args[args.index("--") + 1:]
    os.execv(command[0], command)

Path(env["MOCK_GH_LOG"]).write_text(json.dumps(dict(args=args, env=env, stdin=sys.stdin.read())))
if args == ["auth", "git-credential", "get"]:
    print("username=fixture\npassword=fixture-only\n")
else:
    print("gh output")
sys.exit(int(env.get("MOCK_GH_EXIT", "0")))
'''


class WrapperCase(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(dir="/tmp")
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name).resolve()
        for parent in self.root.parents:
            self.assertFalse(os.path.lexists(parent / ".gh-pass.env"), "Unexpected ancestor config")
        self.home = self.root / "home"
        self.global_file = self.home / ".config" / "gh-pass" / "config.env"
        self.work = self.root / "work" / "repo"
        self.bin = self.root / "bin"
        self.tmp = self.root / "tmp"
        for directory in (self.global_file.parent, self.work, self.bin, self.tmp):
            directory.mkdir(parents=True)
        self.script = Path(shutil.copy2(SCRIPT, self.root / "gh.sh"))
        self.gh = self.bin / "gh"
        self.gh_log = self.root / "gh.json"
        self.pass_log = self.root / "pass.json"
        self.env = {
            "HOME": str(self.home),
            "ZDOTDIR": str(self.home),
            "TMPDIR": str(self.tmp),
            "PATH": f"{self.bin}:/usr/bin:/bin",
            "MOCK_GH_LOG": str(self.gh_log),
            "MOCK_PASS_LOG": str(self.pass_log),
            "GIT_CEILING_DIRECTORIES": str(self.root),
            "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_CONFIG_GLOBAL": str(self.home / ".gitconfig"),
            "GIT_TERMINAL_PROMPT": "0",
        }
        (self.bin / "python3").symlink_to(sys.executable)
        for executable in (self.gh, self.bin / "pass-cli"):
            executable.write_text(PROBE)
            executable.chmod(0o700)

    def invoke(self, *args, cwd=None, stdin="", **overrides):
        self.gh_log.unlink(missing_ok=True)
        self.pass_log.unlink(missing_ok=True)
        return subprocess.run(
            [self.script, *args], cwd=cwd or self.work, env=self.env | overrides,
            input=stdin, capture_output=True, text=True, timeout=10,
        )

    def success(self, *args, **kwargs):
        result = self.invoke(*args, **kwargs)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout

    def gh_env(self, *args, **kwargs):
        self.success(*args, **kwargs)
        return json.loads(self.gh_log.read_text())["env"]


class ExecutionTests(WrapperCase):
    def test_direct_and_pass_preserve_arguments_stdin_output_and_exit_status(self):
        args = ["pr", "list", "--search", "two words", "", "*", "--", "$literal"]
        for settings in ({}, {"GH_TOKEN": "pass://vault/item/token"}):
            with self.subTest(settings=settings):
                result = self.invoke(*args, stdin="payload\n", MOCK_GH_EXIT="17", **settings)
                self.assertEqual(result.returncode, 17, result.stderr)
                self.assertEqual(result.stdout, "gh output\n")
                record = json.loads(self.gh_log.read_text())
                self.assertEqual(record["args"], args)
                self.assertEqual(record["stdin"], "payload\n")
                self.assertEqual(record["env"]["GH_PATH"], str(self.gh))
                self.assertEqual(self.pass_log.exists(), bool(settings))
                self.assertEqual(list(self.tmp.iterdir()), [])

    def test_plain_token_does_not_travel_in_env_command_arguments(self):
        # Catch the old 'env GH_TOKEN=... command' path before it reaches either probe.
        env = self.bin / "env"
        env.write_text(
            '#!/bin/sh\ncase "$*" in *fixture-only*) exit 91;; esac\nexec /usr/bin/env "$@"\n'
        )
        env.chmod(0o700)
        for extra in ({}, {"GH_ENTERPRISE_TOKEN": "pass://vault/item/token"}):
            with self.subTest(extra=extra):
                child = self.gh_env("repo", "view", GH_TOKEN="fixture-only", **extra)
                self.assertEqual(child["GH_TOKEN"], "fixture-only")

    def test_pass_uses_environment_only_and_obeys_masking_setting(self):
        reference = "pass://Work/GitHub Enterprise/token"
        self.global_file.write_text(f"GH_ENTERPRISE_TOKEN={reference}\n")
        for settings, flags in [({}, ["--no-masking"]), ({"GH_PASS_MASK_OUTPUT": "1"}, [])]:
            with self.subTest(settings=settings):
                child = self.gh_env("repo", "view", GH_TOKEN="fixture-only", **settings)
                record = json.loads(self.pass_log.read_text())
                expected = ["run", *flags, "--", str(self.gh), "repo", "view"]
                self.assertEqual(record["args"], expected)
                self.assertEqual(record["env"]["GH_ENTERPRISE_TOKEN"], reference)
                self.assertEqual(child["GH_ENTERPRISE_TOKEN"], reference.replace("pass://", "resolved:"))
                self.assertEqual(child["GH_TOKEN"], "fixture-only")
                self.assertEqual(list(self.tmp.iterdir()), [])

    def test_pass_path_needs_no_writable_temp_directory(self):
        self.tmp.rmdir()
        self.tmp.write_text("not a directory")
        for code in (0, 23):
            result = self.invoke("pr", "list", GH_TOKEN="pass://test/item/token",
                                 MOCK_GH_EXIT=str(code))
            self.assertEqual(result.returncode, code, result.stderr)
            self.assertEqual(self.tmp.read_text(), "not a directory")

    def test_pass_failure_never_falls_back_to_direct_execution(self):
        self.env["GH_TOKEN"] = "pass://vault/item/token"
        self.assertEqual(self.invoke("status", MOCK_PASS_EXIT="42").returncode, 42)
        self.assertFalse(self.gh_log.exists())
        (self.bin / "pass-cli").unlink()
        missing = self.invoke("status")
        self.assertNotEqual(missing.returncode, 0)
        self.assertIn("pass-cli", missing.stderr)
        self.assertFalse(self.gh_log.exists())
        self.assertEqual(list(self.tmp.iterdir()), [])

    def test_git_reads_generated_config_and_runs_the_helper(self):
        self.script = self.script.rename(self.root / """Ada's #1; $HOME "tool" \\ gh.sh""")
        config = Path(self.env["GIT_CONFIG_GLOBAL"])
        config.write_text(self.success("--gh-pass-print-gitconfig"))
        for settings in ({}, {"GH_TOKEN": "pass://vault/item/token"}):
            with self.subTest(settings=settings):
                result = subprocess.run(
                    ["git", "credential", "fill"], cwd=self.work, env=self.env | settings,
                    input="protocol=https\nhost=github.com\n\n",
                    text=True, capture_output=True, timeout=10,
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("password=fixture-only", result.stdout.splitlines())
                record = json.loads(self.gh_log.read_text())
                self.assertEqual(record["args"], ["auth", "git-credential", "get"])
                self.assertIn("host=github.com", record["stdin"].splitlines())
                self.assertEqual(self.pass_log.exists(), bool(settings))

    def test_config_error_stops_git_before_it_tries_another_helper(self):
        config = Path(self.env["GIT_CONFIG_GLOBAL"])
        config.write_text(self.success("--gh-pass-print-gitconfig") +
                          '        helper = "!echo tried > fallback.log"\n')
        self.global_file.write_text("invalid config\n")
        result = subprocess.run(
            ["git", "credential", "fill"], cwd=self.work, env=self.env,
            input="protocol=https\nhost=github.com\n\n",
            text=True, capture_output=True, timeout=10,
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(self.global_file), result.stderr)
        self.assertFalse((self.work / "fallback.log").exists())
        self.assertFalse(self.gh_log.exists())
        self.assertFalse(self.pass_log.exists())

    def test_path_skips_wrapper_symlink_and_hard_link(self):
        shadow = self.root / "shadow"
        shadow.mkdir()
        self.env["PATH"] = f"{shadow}:{self.env['PATH']}"
        link = shadow / "gh"
        for create in (os.symlink, os.link):
            with self.subTest(create=create):
                link.unlink(missing_ok=True)
                create(self.script, link)
                # Stop at discovery, so a regression cannot start a recursive process.
                self.assertIn(f"gh binary: {self.gh}", self.success("--gh-pass-doctor"))

    def test_pass_cli_must_not_point_back_at_the_wrapper(self):
        proton = self.bin / "pass-cli"
        proton.unlink()
        proton.symlink_to(self.script)
        result = self.invoke("--gh-pass-doctor", GH_TOKEN="pass://test/item/token")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pass-cli", result.stderr)

    def test_explicit_binary_wins_and_sets_gh_path(self):
        alternate = Path(shutil.copy2(self.gh, self.root / "another gh"))
        child = self.gh_env(GH_PASS_GH_BIN=str(alternate), GH_PATH="ignored")
        self.assertEqual(child["GH_PATH"], str(alternate))

    def test_binary_lookup_resolves_symlinks_before_parent_components(self):
        sub = self.bin / "sub"
        sub.mkdir()
        link = self.root / "link"
        link.symlink_to(sub)
        directory = link / ".."
        for settings in (
            {"GH_PASS_GH_BIN": str(directory / "gh")},
            {"PATH": f"{directory}:{self.env['PATH']}"},
        ):
            with self.subTest(settings=settings):
                env = self.gh_env(**settings)
                self.assertEqual(Path(env["GH_PATH"]).resolve(), self.gh)

    def test_bad_explicit_binary_never_uses_a_fallback(self):
        shadow = self.root / "self"
        shadow.symlink_to(self.script)
        for candidate in (shadow, self.script, self.root / "missing", self.bin):
            with self.subTest(candidate=candidate):
                result = self.invoke("--gh-pass-doctor", GH_PASS_GH_BIN=str(candidate))
                self.assertNotEqual(result.returncode, 0)
                self.assertTrue(result.stderr)


class ConfigurationTests(WrapperCase):
    def test_help_and_examples_remain_available_with_broken_configuration(self):
        self.global_file.write_text("invalid entry")
        for flag, snippet in [("help", "--gh-pass-trust"), ("print-example-config", "GH_TOKEN="),
                              ("print-gitconfig", "--gh-pass-git-credential")]:
            output = self.success("--gh-pass-" + flag, GH_PASS_GH_BIN=str(self.root / "missing"))
            self.assertIn(snippet, output)
        self.assertFalse(self.gh_log.exists())
        self.assertFalse(self.pass_log.exists())

    def test_missing_nonfile_or_malformed_config_prevents_execution(self):
        malformed = self.root / "broken.env"
        malformed.write_text("GH_TOKEN=pass://vault/item/token\ninvalid line\n")
        for key in ("GH_PASS_ENV_FILE", "GH_PASS_GLOBAL_ENV_FILE"):
            for path in (self.root / "missing", self.bin, malformed):
                with self.subTest(key=key, path=path):
                    result = self.invoke("pr", "list", **{key: str(path)})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(str(path), result.stderr)
                    self.assertFalse(self.gh_log.exists())
                    self.assertFalse(self.pass_log.exists())

    def test_default_file_errors_do_not_expose_values_or_launch_a_command(self):
        for entry in ("GH_TOKEN='private-value", "GH_TOKEN=private-value\0",
                      "GH_PATH=private-value", 'GITHUB_TOKEN=""', "GH_PASS_ENTERPRISE_TOKEN_REF="):
            with self.subTest(entry=entry):
                self.global_file.write_text(entry)
                result = self.invoke("issue", "list")
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(str(self.global_file), result.stderr)
                self.assertNotIn("private-value", result.stderr + result.stdout)
                self.assertFalse(self.gh_log.exists())
                self.assertFalse(self.pass_log.exists())

    def test_invalid_directory_is_not_a_missing_optional_config(self):
        self.global_file.parent.rmdir()
        self.global_file.parent.write_text("not a directory")
        result = self.invoke("status")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(str(self.global_file), result.stderr)
        self.assertFalse(self.gh_log.exists())

    @unittest.skipIf(os.geteuid() == 0, "root can search mode 000 directories")
    def test_inaccessible_global_config_never_falls_back(self):
        self.global_file.write_text("GH_REPO=my/repo\n")
        self.global_file.parent.chmod(0)
        try:
            result = self.invoke("status")
            self.assertNotEqual(result.returncode, 0)
            self.assertIn(str(self.global_file), result.stderr)
            self.assertFalse(self.gh_log.exists())
        finally:
            self.global_file.parent.chmod(0o700)

    def test_parser_and_layers(self):
        self.global_file.write_bytes(
            b"# defaults\r\n\r\nexport GH_HOST='github.com'\r\nGH_REPO=global/repo\r\n"
            b"UNRELATED=ignored\r\nGH_PAGER=cat\r\nGH_TOKEN=first\r\nGITHUB_TOKEN=\"last\""
        )
        extra = self.root / "extra settings.env"
        extra.write_text("GH_REPO=extra/repo\n")
        self.assertEqual(self.gh_env()["GH_PAGER"], "cat")
        env = self.gh_env(GH_PASS_ENV_FILE=str(extra), GH_PAGER="less")
        self.assertEqual(env["GH_HOST"], "github.com")
        self.assertEqual(env["GH_REPO"], "extra/repo")
        self.assertEqual(env["GH_TOKEN"], "last")
        self.assertEqual(env["GH_PAGER"], "less")
        self.assertNotIn("UNRELATED", env)
        self.assertNotIn("GITHUB_TOKEN", env)
        env = self.gh_env(GH_REPO="shell/repo", GH_PASS_REPO="alias/repo")
        self.assertEqual(env["GH_REPO"], "alias/repo")

    def test_literal_values_survive_and_empty_shell_setting_drops_unused_reference(self):
        literal = r"two words $HOME \tail #data"
        self.global_file.write_text(
            f"GH_PAGER=pass://test/pager/value\nGH_EXTRA='{literal}'\n"
        )
        env = self.gh_env(GH_PAGER="")
        self.assertEqual(env["GH_EXTRA"], literal)
        self.assertEqual(env["GH_PAGER"], "")
        self.assertFalse(self.pass_log.exists())

    def test_alternate_global_and_explicit_file_override_credentials(self):
        self.global_file.write_text("GH_HOST=ignored.example\n")
        alternate = self.root / "alternate.env"
        alternate.write_text("GH_TOKEN=pass://vault/item/token\nGH_REPO=alternate/repo\n")
        extra = self.root / "override.env"
        extra.write_text("GITHUB_TOKEN=local\n")
        env = self.gh_env(GH_PASS_GLOBAL_ENV_FILE=str(alternate), GH_PASS_ENV_FILE=str(extra))
        self.assertNotIn("GH_HOST", env)
        self.assertEqual(env["GH_REPO"], "alternate/repo")
        self.assertEqual(env["GH_TOKEN"], "local")
        self.assertNotIn("GITHUB_TOKEN", env)
        self.assertFalse(self.pass_log.exists())

    def test_token_precedence_across_spellings_and_layers(self):
        for suffix in ("TOKEN", "ENTERPRISE_TOKEN"):
            gh, github, alias = f"GH_{suffix}", f"GITHUB_{suffix}", f"GH_PASS_{suffix}_REF"
            self.global_file.write_text(f"{gh}=pass://vault/file/token\n")
            for overrides, expected in [
                ({github: "shell", gh: ""}, "shell"),
                ({github: "shell", gh: "preferred"}, "preferred"),
                ({github: "shell", gh: "pass://vault/shadowed/token", alias: "alias"}, "alias"),
            ]:
                with self.subTest(suffix=suffix, overrides=overrides):
                    env = self.gh_env(**overrides)
                    self.assertEqual(env[gh], expected)
                    self.assertNotIn(github, env)
                    self.assertNotIn(alias, env)
                    self.assertFalse(self.pass_log.exists())

    def test_pass_receives_only_selected_credentials(self):
        env = self.gh_env(
            GH_PASS_TOKEN_REF="pass://vault/selected/token", GH_TOKEN="shadowed",
            GITHUB_TOKEN="pass://vault/unused/token", GITHUB_ENTERPRISE_TOKEN="plain",
        )
        passed = json.loads(self.pass_log.read_text())["env"]
        self.assertEqual(passed["GH_TOKEN"], "pass://vault/selected/token")
        self.assertEqual(env["GH_TOKEN"], "resolved:vault/selected/token")
        aliases = {"GH_PASS_TOKEN_REF", "GITHUB_TOKEN", "GITHUB_ENTERPRISE_TOKEN"}
        for child in (passed, env):
            self.assertEqual(child["GH_ENTERPRISE_TOKEN"], "plain")
            self.assertFalse(aliases & child.keys())

    def test_doctor_redacts_both_token_families_without_executing(self):
        self.global_file.write_text("GITHUB_ENTERPRISE_TOKEN=private-enterprise\n")
        result = self.invoke("--gh-pass-doctor", GH_TOKEN="private-personal")
        self.assertEqual(result.returncode, 0, result.stderr)
        report = result.stdout
        self.assertNotIn("private-", report + result.stderr)
        self.assertIn("GH_TOKEN=<redacted>", report)
        self.assertIn("GH_ENTERPRISE_TOKEN=<redacted>", report)
        self.assertIn(str(self.global_file), report)
        self.assertIn("environment:GH_TOKEN", report)
        self.assertFalse(self.gh_log.exists())
        self.assertFalse(self.pass_log.exists())
