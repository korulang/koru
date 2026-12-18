"""Check staged evidence across repositories, including a partial commit index."""

import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import gate


class LocalDiff(unittest.TestCase):
    def setUp(self):
        local = subprocess.check_output(["git", "rev-parse", "--local-env-vars"], text=True)
        self.enterContext(patch.dict(os.environ, {k: v for k, v in os.environ.items()
                                                 if k not in local.splitlines()}, clear=True))
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.owner = self.root / "owner"
        self.consumer = self.root / "consumer"
        for repo in self.owner, self.consumer:
            repo.mkdir()
            self.git(repo, "init", "-q")
            (repo / repo.name).write_text("original\n")
            self.git(repo, "add", ".")
            self.git(repo, "-c", "user.name=test", "-c", "user.email=test@example.org",
                     "-c", "core.hooksPath=/dev/null", "commit", "-qm", "initial")
        self.index = str(self.root / "partial")
        with patch.dict(os.environ, GIT_INDEX_FILE=self.index):
            self.git(self.consumer, "read-tree", "HEAD")

    def git(self, repo, *args):
        subprocess.run(["git", "-C", repo, *args], check=True)

    def test_foreign_index(self):
        path = self.owner / "owner"
        with patch.dict(os.environ, GIT_INDEX_FILE=self.index):
            self.assertIsNone(gate.file_staged_diff(str(path), self.consumer))
        self.git(self.owner, "rm", "-q", "owner")
        with patch.dict(os.environ, GIT_INDEX_FILE=self.index,
                        GIT_DIR=str(self.consumer / ".git"), GIT_WORK_TREE=str(self.consumer)):
            diff = gate.file_staged_diff(str(path), self.consumer)
            self.assertIn("-original", diff)

    def test_partial_index(self):
        path = self.consumer / "consumer"
        path.write_text("only in partial index\n")
        with patch.dict(os.environ, GIT_INDEX_FILE=self.index):
            self.git(self.consumer, "add", "consumer")
            self.assertIn("+only in partial index", gate.file_staged_diff(str(path), self.consumer))
        self.assertIsNone(gate.file_staged_diff(str(path), self.consumer))


if __name__ == "__main__":
    unittest.main()
