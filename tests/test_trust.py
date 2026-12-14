"""Approval of automatically discovered .gh-pass.env files."""

import stat

from test_gh_pass import WrapperCase


class DirectoryTrustTests(WrapperCase):
    def setUp(self):
        super().setUp()
        self.local = self.work / ".gh-pass.env"
        self.records = self.global_file.parent / "trusted"

    def blocked(self, *args, **kwargs):
        result = self.invoke(*args, **kwargs)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.gh_log.exists())
        self.assertFalse(self.pass_log.exists())
        helper_get = args[:2] == ("--gh-pass-git-credential", "get")
        self.assertEqual(result.stdout, "quit=true\n\n" if helper_get else "")
        return result.stderr

    def test_approval_is_required_even_with_other_credentials(self):
        self.local.write_text("GH_TOKEN=pass://test/item/token\n")
        self.global_file.write_text("GH_TOKEN=private-global\n")
        for command in [("pr", "list"), ("--gh-pass-git-credential", "get"), ("--gh-pass-doctor",)]:
            error = self.blocked(*command, GH_TOKEN="private-shell")
            self.assertIn("--gh-pass-trust", error)
            self.assertIn(str(self.local), error)
            self.assertNotIn("private-", error)
        self.assertFalse(self.records.exists())

    def test_review_change_reapprove_and_revoke(self):
        self.local.write_bytes(b"GITHUB_TOKEN=pass://work/login/token")
        self.success("--gh-pass-trust")
        self.assertFalse(self.pass_log.exists())
        self.assertFalse(self.gh_log.exists())
        self.assertEqual(self.gh_env()["GH_TOKEN"], "resolved:work/login/token")

        # Even a final newline is part of the approved bytes.
        self.local.write_bytes(self.local.read_bytes() + b"\n")
        self.assertIn("--gh-pass-trust", self.blocked("repo", "view"))
        self.local.write_text("GH_TOKEN=private-sample\n")
        self.success("--gh-pass-trust", self.work)
        self.assertEqual(self.gh_env()["GH_TOKEN"], "private-sample")
        self.assertFalse(self.pass_log.exists())

        records = list(self.records.iterdir())
        self.assertEqual(len(records), 1)
        self.assertEqual(stat.S_IMODE(self.records.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(records[0].stat().st_mode), 0o600)
        self.assertRegex(records[0].read_text().strip(), r"^[0-9a-f]{64}$")
        self.success("--gh-pass-untrust")
        self.assertEqual(list(self.records.iterdir()), [])
        self.assertIn("--gh-pass-trust", self.blocked("status"))

    def test_approval_follows_physical_directory_but_never_copies(self):
        self.local.write_text("GH_REPO=team/project\n")
        alias = self.root / "other name"
        alias.symlink_to(self.work, target_is_directory=True)
        self.success("--gh-pass-trust", alias)
        self.assertEqual(self.gh_env()["GH_REPO"], "team/project")
        other = self.root / "another project"
        other.mkdir()
        (other / self.local.name).write_bytes(self.local.read_bytes())
        self.assertIn("--gh-pass-trust", self.blocked("status", cwd=other))
        self.local.unlink()
        self.success("--gh-pass-untrust", alias)
        self.assertEqual(list(self.records.iterdir()), [])

    def test_trust_resolves_a_directory_link_before_dotdot(self):
        self.local.write_text("GH_HOST=github.com\n")
        subdir = self.work / "subdir"
        subdir.mkdir()
        alias = self.root / "link"
        alias.symlink_to(subdir, target_is_directory=True)
        self.success("--gh-pass-trust", alias / "..")
        self.assertEqual(self.gh_env()["GH_HOST"], "github.com")

    def test_each_ancestor_needs_approval_and_overrides_are_ordered(self):
        self.global_file.write_text("GH_REPO=default/repo\nGH_TOKEN=global\n")
        parent = self.work.parent / self.local.name
        parent.write_text("GH_PASS_REPO=work/repo\nGITHUB_TOKEN=parent\n")
        self.local.write_text("GH_PASS_HOST=example.test\nGH_PASS_TOKEN_REF=local\n")
        self.success("--gh-pass-trust")
        self.assertIn(str(parent), self.blocked("pr", "list"))
        self.success("--gh-pass-trust", self.work.parent)
        child = self.work / "sub directory"
        child.mkdir()
        env = self.gh_env(cwd=child)
        self.assertEqual(env["GH_REPO"], "work/repo")
        self.assertEqual(env["GH_TOKEN"], "local")
        self.assertEqual(env["GH_HOST"], "example.test")
        extra = self.root / "extra"
        extra.write_text("GITHUB_TOKEN=explicit\n")
        self.assertEqual(self.gh_env(GH_PASS_ENV_FILE=str(extra))["GH_TOKEN"], "explicit")
        self.assertEqual(self.gh_env(GITHUB_TOKEN="shell")["GH_TOKEN"], "shell")

    def test_trust_rejects_malformed_or_disallowed_settings(self):
        for entry in ["bad entry", "GH_PAGER=cat", "GH_PASS_MASK_OUTPUT=1", "GH_PATH=foo",
                      "GITHUB_OTHER=value", "GH_PASS_GH_BIN=/bin/false"]:
            with self.subTest(entry=entry):
                self.local.write_text(f"# comment\n\n{entry}\n")
                self.assertIn(f"{self.local}:3", self.blocked("--gh-pass-trust"))
                self.assertFalse(self.records.exists())

    def test_directory_file_cannot_be_a_symlink_even_after_approval(self):
        self.local.write_text("GH_REPO=work/project\n")
        self.success("--gh-pass-trust")
        target = self.local.rename(self.work / "other.env")
        self.local.symlink_to(target)
        self.blocked("status")
        self.blocked("--gh-pass-trust")

    def test_invalid_records_are_never_accepted(self):
        self.local.write_text("GH_HOST=github.com\n")
        self.success("--gh-pass-trust")
        record, = self.records.iterdir()
        record.chmod(0o666)
        self.blocked("status")
        record.chmod(0o600)
        record.write_text("broken\n")
        self.blocked("status")
        target = record.rename(self.root / "outside")
        record.symlink_to(target)
        self.blocked("--gh-pass-trust")
        self.assertEqual(target.read_text(), "broken\n")
