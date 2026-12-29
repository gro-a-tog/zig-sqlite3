# Encrypted databases

`sqlite.encryption` opens databases whose files are encrypted. This document
is for users who want to know what the encryption covers and for
contributors who change it. It describes what is protected and what is not,
the three files, and the reasons for the choices.

## What it does

`encryption.open` puts a VFS between SQLite and the VFS that keeps the
files. SQLite works with plain pages in memory. The VFS encrypts each page
when SQLite writes it and decrypts it when SQLite reads it. So every table,
index, name and statement in the file is covered, and no SQL text changes.

The VFS encrypts the three files that SQLite writes for a database:

- the database
- the write-ahead log, `-wal`
- the rollback journal, `-journal`

SQLite writes other files for temporary tables, large sorts, `VACUUM` and
savepoints. An encrypted connection sets `PRAGMA temp_store = MEMORY`, which
keeps all of that in memory, and the VFS refuses to open any such file.

The shared memory of the write-ahead log, `-shm`, is not encrypted. It holds
no content, but the numbers of the pages in the log, and SQLite's checksum of
their plain content. Someone who guesses all of that content can check the
guess with it. SQLite deletes the file when the last connection closes.

## What it protects against, and what it does not

Someone who gets the files, and not the key, cannot read them. If they
change, move or swap bytes, or cut a file short, SQLite reports
`error.InputOutput` with the code `io_error_data` when it reads the place, and
returns nothing from there. The limits of that, and of the encryption as a
whole, are these:

- **The key is as secret as the data.** A key in a file beside the database
  protects nothing from someone who takes both.
- **Old copies are valid.** Someone who can write to the disk can put back
  an older copy of the database, of its log or journal, or of one page of the
  database. The newer data is lost then, and nothing reports it when a whole
  file was put back.
- **After a crash, damage can look like the crash.** SQLite expects that a
  crash cut off the end of the log or of the journal, and takes the first
  frame or record that is not whole for that end. After a crash, a changed
  byte or a file that was cut short has this effect:
  - The log ends at the damaged frame, as in a plain database, and the
    transactions after it are lost. When a checkpoint had already copied some
    of their pages into the database, those pages stay, so the database can
    hold a part of a transaction.
  - A rollback reports a damaged record when it is known to have been whole.
    SQLite's default, `PRAGMA synchronous = FULL`, syncs the records before
    it counts them, so that is every record it counted. A long transaction
    has more than one header, though, and a journal that was cut off before a
    later one looks like a shorter journal. SQLite takes it for one, plain or
    encrypted, and rows that were never committed stay.
  - With `NORMAL` and `OFF` the rollback ends at the damaged record, and rows
    that were never committed stay. This is worse than in a plain database:
    SQLite's checksum of a record covers one byte in 200, so it mostly puts
    the page back with the wrong byte in it and goes on.
  - A power cut in the middle of writing a journal's header may leave a part
    of its 85 bytes. An encrypted database then reports damage at every read,
    where a plain one rolls back. Disks write a sector of 512 bytes whole, so
    this takes a disk that does not.
- **An old transaction may read zeros from a page that was changed.** In WAL
  mode a transaction can still read a page that a later one freed. When a byte
  of that page was changed in the database, it reads as zeros, since a free
  page may hold anything. A value that lies there comes back with zeros in it.
- **A file that was emptied is a new database.** SQLite says the same of any
  empty file.
- **Sizes and times are visible.** The files show how many pages there are,
  which pages a transaction changed, the page size and the format version.
- **Memory is not protected.** The pages in SQLite's cache and the keys are
  plain while the database is open. The system may write memory to swap.
- **Blocks that were free stay on the disk.** `encryptFile` deletes the
  plain files. Their content stays in the free blocks of the disk until
  something overwrites them. On a solid state disk only a trim removes it.
- **Other names of the file keep the plain text.** `encryptFile` puts a new
  file in the place of the old one. A hard link to the old file, a backup
  or a snapshot still has the plain database.

## What an encrypted connection refuses

- `ATTACH` of a file and `VACUUM INTO` a file fail with `error.CannotOpen`,
  since there is no way to give the other file a key. `ATTACH ':memory:'`
  works. A connection that takes URIs can still attach a plain file:
  `ATTACH 'file:other.db?vfs=unix'` names a VFS that does not encrypt. Open
  with `flags.uri` only when no such text comes from elsewhere.
- A filename that leads past the VFS fails with `error.Misuse`: `:memory:`,
  and a URI with `vfs=` or `mode=memory`.
- `PRAGMA journal_mode = MEMORY` and `OFF` fail with `error.SqlLogic`. The
  section on free pages gives the reason.
- `VACUUM` to another page size fails and leaves the database as it was.
- Memory-mapped reads stay off, since a map would show SQLite the encrypted
  pages.

## An existing database

`encryptFile` turns a plain database into an encrypted one:

1. It locks the database for itself. It fails with `error.Busy` when another
   connection has the database open in WAL mode, or is in a transaction.
2. It reads the file once from start to end, so that the checks find the
   pages in memory. It runs `PRAGMA integrity_check` and stops with
   `error.Corrupt` when the database is damaged. One kind of damage passes: an
   index that lacks rows which its table has.
3. It creates `<name>-encrypting` with mode 0600 and copies the database
   into it with `VACUUM INTO`.
4. It opens the copy with the key, checks it in the same way, and compares
   the schema and the number of rows of each table. `VACUUM INTO` copies an
   index as it is, so a copy with a complaint gets `REINDEX`. Complaints that
   are left, as about a `UNIQUE` index over two equal rows, have to be the
   same in the plain database.
5. It syncs the copy.
6. It moves the write-ahead log of the plain database into its file and takes
   the file out of WAL mode, deletes what is left of the old log and journal,
   renames the copy over the database, and syncs the directory.

The plain database is whole until the rename and the encrypted one is whole
after it. When the process dies in between, the next call deletes the
unfinished copy and starts again. The disk needs room for both files.

Up to step 6 `encryptFile` only reads the plain database. When it fails there,
each of its files is byte for byte as it was, and the copy is gone:

| What stops it | Error |
| --- | --- |
| The database is damaged, or the disk cannot read a part of it | `error.Corrupt` |
| The disk is full | `error.NoSpaceLeft` |
| The disk fails to write or sync the copy, or a disk quota is reached | `error.InputOutput` |
| The file or its directory may not be written | `error.ReadOnly`, `error.AccessDenied` or `error.CannotOpen` |

There are two exceptions. A rollback journal that a crash left is rolled back
first, as by every program that opens the database. And a failure in step 6
leaves the plain database whole, but with the log moved into it and a few
bytes of its header changed.

Close every other connection first. One that keeps a rollback journal and is
in no transaction holds no lock, so SQLite cannot tell that it is there. It
goes on with the old file, which has no name any more. Its next write fails
with `error.ReadOnly` in the journal modes `DELETE`, `TRUNCATE` and `PERSIST`.
In the modes `MEMORY` and `OFF` SQLite confirms the write, and it is lost.

A damaged database does not convert: `encryptFile` fails with `error.Corrupt`
and leaves it as it was. An index with an entry that its table lacks shows
that the table lost a row, and a page that nothing leads to may hold rows. A
copy would lose both without a trace, while the `.recover` command of SQLite's
shell can still find them in the plain file. `encryptFile` also refuses a
partial index with too few entries, since it cannot count them, and a
database with 100 complaints, since SQLite lists no more.

`encryptFile` was not tested on Windows. The rename there should fail while
another program has the database open.

A program that opens the encrypted file with plain SQLite gets
`error.NotADatabase` at its first statement and changes nothing.

## The cipher

The cipher is AEGIS-256 from `std.crypto.aead.aegis`. It has a nonce of 32
bytes and a tag of 16. Each write draws a new random nonce, so the nonce has
to be long enough that two never meet in the life of a file. That rules out
AES-GCM with its 12 bytes.

XChaCha20-Poly1305, with 24 bytes, was the other candidate. This is the time
for one page of 4096 bytes on an AMD64 processor, the median of 9 runs:

| | AEGIS-256 | XChaCha20-Poly1305 |
|---|---|---|
| encrypt, with AES instructions | 0.40 µs | 3.84 µs |
| decrypt, with AES instructions | 0.43 µs | 3.87 µs |
| encrypt, without them | 36.4 µs | 8.2 µs |
| decrypt, without them | 34.5 µs | 8.2 µs |

Nearly every processor in use has the instructions. On x86-64 the build
compiles the cipher twice and chooses at run time, so a program built for
the baseline processor uses them too. On other processors the target of the
build decides.

The nonces come from `std.Random.DefaultCsprng`, which each connection seeds
from the system with `std.Io.randomSecure`.

### Keys

HKDF-SHA256 derives every key from the caller's key:

| Key | Info string |
|---|---|
| pages, log frames and journal records, and the 4 bytes that check a key | `zig-sqlite3 page` and the 8 bytes of salt in the database |
| journal headers | `zig-sqlite3 journal header` and the same salt |

A new database draws a new salt, so two databases with one key share neither
of the two keys.

### What a tag covers

Besides the encrypted bytes, each tag covers the kind of the block, its
place, and the bytes beside it that stay plain. A page that is moved to
another place, or that comes from another file, does not open.

| Kind | Place |
|---|---|
| page of the database | page number |
| frame of the log | offset in the file |
| record of the journal | offset in the file |
| header of the journal | offset in the file |

## The database file

SQLite reserves 48 bytes at the end of each page for the VFS, with
`SQLITE_FCNTL_RESERVE_BYTES`. A page of 4096 bytes is stored as

| Bytes | Content |
|---|---|
| 0–4047 | the page, encrypted |
| 4048–4079 | the nonce |
| 4080–4095 | the tag |

The first 24 bytes of page 1 stay plain, since SQLite reads them before it
holds a lock:

| Bytes | Content |
|---|---|
| 0–3 | `b5 5a 53 31`, in the place of "SQLite format 3" |
| 4–11 | the salt |
| 12–15 | the check of the key |
| 16–23 | the page size, the format versions and the reserved bytes, as SQLite writes them |

A wrong key fails the check, so `open` returns `error.WrongKey` before it
reads a page.

### Free pages

SQLite does not write a page that it has put on the list of free pages, so a
crash can leave anything in one. It reads such a page all the same in a few
cases, such as a backup. A page whose tag does not match is therefore looked
up in that list, as it was before the transaction under way. A free page
reads as zeros, and any other is damage.

The same holds for a page past the end of the file. SQLite asks for one when
a transaction added a page and freed it again before it was written, and takes
zeros for an answer. The VFS gives them only when the page is free, or when
the database had fewer pages before the transaction. So a file that was cut
short is damage, though SQLite itself would read zeros from it.

That state is in the log or in the rollback journal, which is why a journal
in memory is refused.

## The write-ahead log

The header is SQLite's, with the version `0x5a533101`. A SQLite without this
VFS does not know that version, and refuses the log instead of taking it for
an empty one.

SQLite writes the header of a frame and then its page. The VFS holds the
header back and writes both at once:

| Bytes | Content |
|---|---|
| 0–15 | the page number, the size of the database after a commit, and the salts of the log |
| 16–23 | SQLite's checksums, encrypted |
| 24– | the page, encrypted, then the nonce and the tag |

The checksums would tell whether two pages are equal, so they are encrypted
with the page.

SQLite draws new salts each time it starts the log again. A frame of an
earlier log would open at its old offset, so each read compares the frame's
salts with those in the header, and another salt is damage. SQLite leaves
the salts of a frame zero while it still has to renew the frame's checksum.
The VFS writes the salts of the header in their place.

After a crash SQLite reads the log from its start. A frame that does not
open then reads as zeros, which SQLite takes for the end of the log. In all
other reads such a frame is damage.

## The rollback journal

A header takes the first 85 bytes of a sector of 512 bytes:

| Bytes | Content |
|---|---|
| 0–27 | SQLite's fields, with the magic number `00 5a 53 31 6a 72 6e 6c` |
| 28 | whether the records were synced before they were counted |
| 29–36 | the salt of the database |
| 37–84 | the nonce and the tag |

The leading zero tells a SQLite without this VFS that there is nothing to
roll back, so it leaves the file alone.

The salt says which database the journal belongs to. Without it, a journal
of another database with the same key would roll this one back to the other's
size. A new database has a journal before it has a page, so the first header
draws the salt, and page 1 takes it from there. While the database has no
page, the header's own salt gives the key.

SQLite reads the fields of a header one by one, and the magic number of the
last header of its own transaction not at all. The VFS checks the tag at each
of these reads.

A record has the page number in the clear and then the page and SQLite's
checksum, encrypted, with a nonce and a tag in the 48 reserved bytes. It has
the size that SQLite gives it.

A record that does not open, or that the file ends in, is damage when it was
synced, or when the connection wrote it itself. Otherwise it is where a power
failure cut the journal off, before SQLite changed the database.

## Damage and SQLite's cache

A read that finds damage returns `SQLITE_IOERR_DATA`, as SQLite's own
`ext/misc/cksumvfs.c` does. The code has to be one of the I/O errors: SQLite
empties its cache after a rollback that failed with one, and keeps the
changed pages after any other error.
