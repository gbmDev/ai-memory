"""Exercise the fork's actual PowerShell rotation against disposable archives."""
import os
from pathlib import Path
import sqlite3
import subprocess
import tarfile
import tempfile
import unittest

WINDOWS = Path(__file__).resolve().parents[2] / "packaging" / "windows"


@unittest.skipUnless(os.name == "nt", "requires native Windows PowerShell")
class WindowsMaintenance(unittest.TestCase):
    def test_rotation(self):
        for kind in ("failed", "empty", "invalid", "duplicate", "truncated", "valid"):
            with self.subTest(kind=kind), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                data = root / "data"
                (data / "logs").mkdir(parents=True)
                backups = root / "backups"
                backups.mkdir()
                previous = backups / "weekly-old.tar.gz"
                previous.write_bytes(b"keep me")
                db = root / "fixture.sqlite"
                if kind in ("empty", "invalid"):
                    db.write_bytes(b"" if kind == "empty" else b"!" * 4096)
                else:
                    conn = sqlite3.connect(db)
                    try:
                        for table in ("pages", "projects", "sessions", "observations"):
                            conn.execute(f"CREATE TABLE {table} (id INTEGER PRIMARY KEY)")
                    finally:
                        conn.close()
                archive = root / "fixture.tar.gz"
                with tarfile.open(archive, "w:gz") as out:
                    out.add(db, "db/memory.sqlite")
                    if kind == "duplicate":
                        out.add(db, "db/memory.sqlite")
                if kind == "truncated":
                    archive.write_bytes(archive.read_bytes()[:-6])
                exe = root / "fixture.cmd"
                exe.write_text(
                    '@echo off\ncopy /b "%~dp0fixture.tar.gz" "%~5" >nul\n'
                    f'exit /b {int(kind == "failed")}\n', encoding="ascii")
                # The enumerator may spell a short or noncanonical path differently.
                env = dict(os.environ, AI_MEMORY_EXE=str(exe), AI_MEMORY_DATA_DIR=str(data),
                           AI_MEMORY_BACKUP_DIR=str(data / ".." / "backups"), CONTEXT_MODE_CLI="",
                           USERPROFILE=tmp, LOCALAPPDATA=tmp)
                subprocess.run(["powershell.exe", "-NoProfile", "-NonInteractive", "-File",
                                str(WINDOWS / "ai-memory-maintenance.ps1"), "-KeepBackups", "1"],
                               env=env, cwd=root, check=True, timeout=60)
                files = list(backups.iterdir())
                self.assertEqual(len(files), 1)
                if kind == "valid":
                    self.assertFalse(previous.exists())
                    self.assertTrue(files[0].match("weekly-*.tar.gz"))
                    self.assertEqual(files[0].read_bytes(), archive.read_bytes())
                else:
                    self.assertEqual(previous.read_bytes(), b"keep me")
                    self.assertIn("backup FAILED", (data / "logs/maintenance.log").read_text())


if __name__ == "__main__":
    unittest.main()
