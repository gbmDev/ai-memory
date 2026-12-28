"""Read only the database member in a local backup and check it before rotation."""
from contextlib import closing
import gzip
from pathlib import Path
import shutil
import sqlite3
import sys
import tarfile
import tempfile


def verify(archive):
    with tempfile.TemporaryDirectory(dir=archive.parent) as temp:
        database = Path(temp) / 'memory.sqlite'
        with gzip.open(archive, 'rb') as stream:
            with tarfile.open(fileobj=stream, mode='r|') as bundle:
                for member in bundle:
                    if member.name not in ('db/memory.sqlite', './db/memory.sqlite'):
                        continue
                    if not member.isfile() or member.size < 512 or database.exists():
                        raise ValueError('invalid or duplicate database member')
                    with bundle.extractfile(member) as src, database.open('xb') as dst:
                        shutil.copyfileobj(src, dst)
                    if database.stat().st_size != member.size:
                        raise ValueError('incomplete database')
            while stream.read(1024 * 1024):
                pass  # Verify gzip trailer.
        with closing(sqlite3.connect(database.as_uri() + '?mode=ro&immutable=1', uri=True)) as db:
            db.execute('PRAGMA trusted_schema=OFF')
            for table in ('pages', 'observations', 'sessions', 'projects'):
                db.execute('SELECT id FROM ' + table + ' LIMIT 1').fetchone()
            if db.execute('PRAGMA quick_check').fetchall() != [('ok',)]:
                raise ValueError('failed SQLite quick_check')
            if db.execute('PRAGMA foreign_key_check').fetchone() is not None:
                raise ValueError('invalid foreign keys')


if __name__ == '__main__':
    verify(Path(sys.argv[1]).resolve(strict=True))
