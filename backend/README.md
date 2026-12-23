# OSML server

How to install, run and look after the OSML server.

- [Requirements](#requirements)
- [Install and start](#install-and-start)
- [Run with Docker](#run-with-docker)
- [Behind Tailscale](#behind-tailscale)
- [Stopping the server](#stopping-the-server)
- [Where things live on disk](#where-things-live-on-disk)
- [Import folders](#import-folders)
- [Admin tool](#admin-tool)
- [Settings](#settings)
- [Last.fm scrobbling](#lastfm-scrobbling-operator-guide)
- [What the server keeps, and for how long](#what-the-server-keeps-and-for-how-long)
- [Tests](#tests)

## Requirements

```sh
brew install uv ffmpeg chromaprint                            # macOS
sudo apt install ffmpeg libarchive-dev libchromaprint-tools   # Debian, Ubuntu; uv from its install page
```

| Needs | Why |
| --- | --- |
| Linux or macOS | The server locks its data folder with `flock`. |
| [uv](https://docs.astral.sh/uv/) | Runs the server on Python 3.12, and downloads that Python when it is missing. |
| `ffmpeg` and `ffprobe` on `PATH` | `ffprobe` checks every file before import; without it nothing is imported. `ffmpeg` writes tag edits, reads cover art, transcodes, converts formats and computes the audio hash that finds exact duplicates. |
| libarchive | The server does not start without it. macOS ships it. To use another copy, set the environment variable `LIBARCHIVE` to the library file. |
| `fpcalc` (Chromaprint 1.5 or later), optional | Fingerprints tracks, so Possible duplicates in the app also finds copies encoded differently. Without it only copies with identical audio are found. |

## Install and start

Run the server and the admin tool from this `backend/` folder: both read `.env` from the working directory, and the default folders resolve against it.

1. Install the dependencies:

   ```sh
   uv sync
   ```

2. Create the master admin's password file, outside the repository:

   ```sh
   mkdir -p ~/.config/osml && chmod 700 ~/.config/osml
   touch ~/.config/osml/admin-password && chmod 600 ~/.config/osml/admin-password
   echo "$HOME/.config/osml/admin-password"
   ```

   Write the password (8 to 1024 characters) in that file on one line. The `echo` prints the file's full path.

3. Create `backend/.env` and run `chmod 600 .env`. Use the full path the `echo` printed; `~` is not expanded in `_FILE` settings.

   ```dotenv
   OSML_ADMIN_USERNAME=admin
   OSML_ADMIN_PASSWORD_FILE=/home/you/.config/osml/admin-password
   ```

4. Start the server:

   ```sh
   uv run uvicorn app.main:app --host 0.0.0.0 --port 8000 --workers 1 --timeout-graceful-shutdown 30
   ```

5. Check it from another device: open `http://<this computer's address>:8000/` in a browser. It answers `{"message":"Healthy"}`. If it does not, a firewall may be blocking the port. Find the address with `ipconfig getifaddr en0` (macOS, Wi-Fi) or `hostname -I` (Linux).

6. In the app, enter the server's address (see [`../frontend/README.md`](../frontend/README.md)). On iPhone, iPad and Mac a server on another computer needs an `https://` address ([Behind Tailscale](#behind-tailscale) is one way to get one). On the other platforms `http://192.168.1.20:8000` works, and on the server's own computer `http://localhost:8000`.

About the start command:

- `--host 0.0.0.0` lets other devices connect to the server directly. Without it, only programs on this computer can (a proxy such as [Tailscale Serve](#behind-tailscale) is one).
- `--workers 1` is required. The server takes `osml.lock` in the data folder at start; a second process or worker on the same data folder refuses to start and logs `Startup refused: another OSML process is using this data folder (it holds osml.lock) ...`.
- `http://` is not encrypted on the network.

**Signup is open by default:** anyone who can reach the port can create an account in the app. Add `OSML_SIGNUP_ENABLED=false` to `.env` if only you should have one.

### Which address the server sees

Sign-in is limited per network address: 20 attempts in 5 minutes, covering log in, sign-up and account deletion. Devices that reach the server from one address share that limit.

- **Directly:** each device has its own address.
- **Behind a proxy on this computer** (connecting to `127.0.0.1`): the server takes the device's address from the last `X-Forwarded-For` entry, so the proxy must set or append to that header. A proxy that passes a client's own header on unchanged lets the client choose its address and get past the limit; with no header at all, every device counts as one. Do not set `FORWARDED_ALLOW_IPS=*`: any client could then choose its address.
- **Behind a proxy on another computer:** every device counts as one.
- **Docker:** the server can see one address for every device (Docker Desktop on Mac and Windows does this). With a proxy on this computer in front of the container, every device counts as one unless the container uses the host network. On Linux, to have it see each device's own, replace `ports` in `docker-compose.yml` with `network_mode: host`; the server then listens on port 8000, whatever `OSML_PORT` says.

### Master admin

- `OSML_ADMIN_USERNAME` and one of `OSML_ADMIN_PASSWORD` or `OSML_ADMIN_PASSWORD_FILE` are required on every start.
- The username is 3 to 32 ASCII letters, digits, `_` or `-`, not starting with `-`.
- A changed username renames the admin; it is refused if another user has that name.
- A changed password is hashed again and ends the admin's sessions.
- The server warns at start when `.env`, the password file or a Last.fm key file is readable by group or others.

**Key and password files.**

- Keep the password file and the Last.fm key files outside the repository, for example in `~/.config/osml/` (folder `chmod 700`, each file `chmod 600`). Git ignores `.env` and the default folders, but not other files you put in the clone.
- In a `_FILE` setting, a relative path is read from the working directory, and one line break at the end of the file is ignored.

### Storage limit

Every user, the master admin included, may upload through the app until their library files and the uploads waiting on the server reach their storage limit: 100 GiB by default. Files put in an import folder count toward the limit but are never refused for it.

- Server-wide: `STORAGE_LIMIT_DEFAULT_BYTES=500G` in `.env`, or `none`. Read at start.
- One user: `uv run python -m app.cli users set-storage-limit NAME SIZE|none|default`. Takes effect at once.

## Run with Docker

Docker builds the server from this clone and keeps it running: it starts at boot and restarts after a crash. Tested on macOS only; Linux and Windows should work but are untested.

### Start

```sh
cd backend/docker
./setup.sh
docker compose up -d
```

- `setup.sh` writes `.env` (your user and group ID, the admin username) and `admin-password` (typed hidden), both `chmod 600`. It never overwrites either file.
- The first `up` builds the image, which takes a few minutes. `osml-files/` appears next to the compose file with an empty `music/`, `import/` and `import-users/`.
- Open `http://<this computer's address>:8000/` in a browser: it answers `{"message":"Healthy"}`. Then sign in as the admin in the app; for the address to enter, see step 6 of [Install and start](#install-and-start).

**Without bash:** copy `.env.example` to `.env`, set `PUID` and `PGID` to what `id -u` and `id -g` print, and set `OSML_ADMIN_USERNAME`. Write the password on one line in a file named `admin-password` next to it. On Windows the server then warns that the file is readable by others; that is harmless.

**Signup is open.** Anyone on the same Wi-Fi or network can create an account. If the port can be reached from the internet, anyone at all can. Exposing the server to the internet is not recommended: the traffic is unencrypted `http://`. To close signup, add `OSML_SIGNUP_ENABLED=false` to `.env` and run `docker compose up -d`.

### Everyday use

| Task | Command (in `backend/docker/`) |
| --- | --- |
| Add music | Drop files in `osml-files/import/` (admin) or `osml-files/import-users/<folder>/`. On Mac and Windows they can take up to a minute to appear. |
| Stop / start | `docker compose stop` (allows 75 seconds) / `docker compose start` |
| Logs | `docker compose logs` (kept: 3 files of 10 MB) |
| Admin tool | `docker compose exec osml osml-admin users list` |
| Upgrade | `git pull`, then `docker compose up -d --build`. The database and your files are kept; the server updates the database format on start. |
| Change a setting | Edit `.env`, then `docker compose up -d`. Any setting from [Settings](#settings) works there. |

- `osml-admin` runs the [admin tool](#admin-tool) as your user, so it never leaves files owned by root.
- `users delete`, `library write-marks` and `lastfm purge` need the server stopped: `docker compose stop`, then `docker compose run --rm osml osml-admin users delete NAME`, then `docker compose start`.
- Auto-restart comes from `restart: unless-stopped` in `docker-compose.yml`; remove that line to turn it off. On Mac and Windows, set Docker Desktop to start when you log in.
- The port is `OSML_PORT` in `.env`; the files folder is `OSML_FILES_DIR`.

### Where data lives, and how big it gets

| Place | What | Size |
| --- | --- | --- |
| `osml-files/` (your disk) | `music/`, `import/`, `import-users/`, and the server's working folders inside `music/` | your library |
| the Docker volume `osml_data` | database, cover art, transcode cache, the admin's pre-encoded copies, `osml.lock` | database: small. Cover art: about 420 MB per 1,000 albums (measured on 4 albums, 10 tracks: each album's embedded cover is kept once, as it is, from 60 KB to 870 KB). Transcode cache: up to `ENCODED_CACHE_SIZE_GB` (5 GB). Pre-encoded copies: none while the admin's streaming quality is "original"; otherwise a full transcoded copy of the admin's library, with no limit. |

### Backup and restore

In `backend/docker/`. A backup is worth only what one tried restore has shown.

Back up, with the server stopped. This replaces an `osml-data.tar.gz` already in this folder:

```sh
docker compose stop
docker run --rm -v osml_data:/data -v "$PWD":/backup --entrypoint tar osml-server -czf /backup/osml-data.tar.gz -C /data .
docker compose start
```

This covers the database, cover art and caches. Back up `osml-files/` like any folder. Keep backups [at most 30 days](#backups-and-the-request-log-at-most-30-days).

**Restore** `osml-data.tar.gz` from this folder, one step at a time. Steps 1 to 5 delete nothing but what step 3 itself unpacked. The volume needs room for the old data and the unpacked backup at once.

1. Stop the server:

   ```sh
   docker compose stop
   ```

2. Test the backup. Go on only if it prints `backup OK`:

   ```sh
   docker run --rm -v "$PWD":/backup:ro --entrypoint sh osml-server -c 'gzip -t /backup/osml-data.tar.gz && tar -tzf /backup/osml-data.tar.gz > /dev/null && echo "backup OK"'
   ```

3. Unpack it beside the live data, which stays as it is. Go on only if it prints `unpacked OK`:

   ```sh
   docker run --rm -v osml_data:/data -v "$PWD":/backup:ro --entrypoint sh osml-server -c '
     set -e
     if [ -e /data/restore-old.part ] || { [ -e /data/restore-old ] && [ -e /data/restore-new ]; }; then
       echo "step 4 stopped half-way: run step 4 again"; exit 1
     fi
     if [ -e /data/restore-old ]; then echo "restore-old is already there"; exit 1; fi
     if [ -e /data/restore-new ]; then echo "restore-new is already there"; exit 1; fi
     rm -rf /data/restore-new.part
     mkdir /data/restore-new.part
     tar -xzpf /backup/osml-data.tar.gz -C /data/restore-new.part
     cd /data/restore-new.part
     rm -rf restore-new restore-new.part restore-old restore-old.part
     if [ ! -f database/database.db ]; then echo "no database in this backup"; exit 1; fi
     mv /data/restore-new.part /data/restore-new
     echo "unpacked OK"'
   ```

4. Swap it in. The old data moves to `restore-old` in the volume:

   ```sh
   docker run --rm -v osml_data:/data --entrypoint sh osml-server -c '
     set -e
     cd /data
     if [ ! -d restore-new ]; then
       if [ -d restore-old ]; then echo "already swapped: go on with step 5"; else echo "nothing to swap in: run step 3"; fi
       exit 1
     fi
     if [ ! -d restore-old ]; then
       if [ ! -f restore-new/database/database.db ]; then echo "no database in restore-new"; exit 1; fi
       mkdir -p restore-old.part
       for f in * .[!.]* ..?*; do
         case $f in restore-new|restore-new.part|restore-old.part) continue ;; esac
         if [ -e "$f" ] || [ -L "$f" ]; then mv -- "$f" restore-old.part/; fi
       done
       mv restore-old.part restore-old
     fi
     cd restore-new
     for f in * .[!.]* ..?*; do
       if [ -e "$f" ] || [ -L "$f" ]; then mv -- "$f" ../; fi
     done
     cd ..
     rmdir restore-new
     echo "swapped OK"'
   ```

   **If step 4 stops half-way** (an error that is not one of its own messages, or a lost terminal), **do not start the server and delete nothing.** Fix the cause and run step 4 again, until it prints `swapped OK` or `already swapped`.

5. Start the server, then check that `http://localhost:8000/` (or your `OSML_PORT`) answers and that you can sign in to the app:

   ```sh
   docker compose up -d
   ```

6. Only when you are sure, remove the old data:

   ```sh
   docker run --rm -v osml_data:/data --entrypoint rm osml-server -rf /data/restore-old
   ```

- **Step 2 failed:** `docker compose up -d` runs the server on the live data again.
- **Step 3 says `restore-new` is already there:** a copy waits to be swapped in: a backup unpacked by an earlier step 3, or **your old data** if you were going back. Step 4 swaps it in. Only if you are sure it holds nothing you need, remove it with `docker run --rm -v osml_data:/data --entrypoint rm osml-server -rf /data/restore-new`.
- **Step 3 says `restore-old` is already there:** an earlier restore left it. Start the server and check that it has your data. If it does, run step 6, then begin again. If it does not, go back to the old data (below) first.
- **Step 3 says step 4 stopped half-way:** do not start the server; run step 4 until it prints `swapped OK`.
- **Step 3 failed with any other message:** the live data is untouched. Fix the cause and run step 3 again (it removes its own unfinished copy), or `docker compose up -d` to go on with the live data.
- **To go back to the old data** (only after `swapped OK`, before step 6): stop the server, run the command below, then step 4 (not step 3) and step 5. The data from the backup is then in `restore-old`.

  ```sh
  docker run --rm -v osml_data:/data --entrypoint sh osml-server -c '
    set -e
    if [ -e /data/restore-new ]; then echo "restore-new is already there: if you were going back, run step 4"; exit 1; fi
    if [ ! -f /data/restore-old/database/database.db ]; then echo "there is no old data to go back to"; exit 1; fi
    mv /data/restore-old /data/restore-new'
  ```

- An account deleted after the backup was made comes back with it: delete it again.

**`docker compose down -v` and `docker volume prune` delete the database:** every account, playlist and play history. The music in `osml-files/` survives.

### Platform notes

- **Mac and Windows:** the volume lives inside Docker Desktop's virtual disk, which has its own size limit (Docker Desktop settings, Resources).
- **Windows:** a files folder inside WSL is faster than one on the C: drive.

### Troubleshooting

- **The server keeps restarting:** `docker compose logs` names the setting it refuses.
- **Port 8000 is in use:** set another `OSML_PORT` in `.env`.
- **Files in `osml-files/` belong to root (Linux):** check `PUID` and `PGID` in `.env` against `id -u` and `id -g`.
- **Docker Desktop's disk is full (Mac, Windows):** raise its disk limit in Docker Desktop settings.
- **An import shows up late:** on Mac and Windows it can take up to a minute.

## Behind Tailscale

For a server at home that a few people reach from outside, with no port opened to the internet. [Tailscale Serve](https://tailscale.com/docs/features/tailscale-serve) gives it an `https://` address inside your private Tailscale network.

The app on iPhone, iPad and Mac accepts only an `https://` address for a server on another computer. `http://` works only for `localhost`, `127.0.0.1` and `::1`.

**Set up.** Install Tailscale on the server's computer and sign in. Serve needs [HTTPS certificates](https://tailscale.com/docs/how-to/set-up-https-certificates) enabled for your network. Then, with the server running on port 8000 (use your own port in the command if it differs; with Docker that is `OSML_PORT`):

```sh
tailscale serve --bg 8000
tailscale serve status
```

`status` shows the address, such as `https://music.example.ts.net`. Enter the whole name in the app.

**Let people in.** Either [share the server's computer](https://tailscale.com/docs/features/sharing) with them, which gives them that computer only, or [invite them to your network](https://tailscale.com/docs/features/sharing/how-to/invite-any-user). Send them the address and [`CONNECTING.md`](../CONNECTING.md).

**Signup is still open** to everyone who can reach the server. Once your people have their accounts, set `OSML_SIGNUP_ENABLED=false` (see [Settings](#master-admin-and-signup)). While it is closed, nobody can create an account.

**Sign-in limit** (see [Which address the server sees](#which-address-the-server-sees)). Serve is a proxy on this computer and puts the caller's Tailscale address in `X-Forwarded-For`:

- Without Docker, or with `network_mode: host`: each device has its own limit.
- With Docker's published port, as in `docker-compose.yml`: every device counts as one, so all of them share the 20 attempts.

**The port stays open** beside Serve: plain `http://` still reaches the server on your network.

- Without Docker, leave `--host 0.0.0.0` out of the start command: then only this computer, and so Serve, reaches it.
- With Docker, the port is published on every network address of the computer. To publish it to this computer only, set the line under `ports` in `docker-compose.yml` to `"127.0.0.1:${OSML_PORT:-8000}:8000"` and run `docker compose up -d`. With a Docker Engine older than 28.0.0, computers on the same network can still reach it.

## Stopping the server

Send it one SIGTERM (what `systemctl stop` and `docker stop` send).

- It stops taking requests, gives the requests in flight up to 30 seconds, ends those still running, puts unfinished work back and exits.
- The app sends an interrupted upload again when the server is back. An interrupted conversion runs again after the next start.
- Whatever stops the server must wait at least 75 seconds before killing it: a stop takes about 30 seconds, more during a long import. Docker waits 10 seconds by default; use `stop_grace_period: 75s` in a compose file or `docker stop -t 75`.
- Without `--timeout-graceful-shutdown 30`, a stop waits for the slowest upload or listener, with no limit.
- Send no second signal: a SIGINT after the SIGTERM makes the web server exit at once, without the application's shutdown.
- Started through `uv run`, the process exits with status 143 after a normal stop. Tell a supervisor that expects 0 to accept 143.

## Where things live on disk

With the default settings:

```text
backend/
├── .env
├── data/                    APP_DATA_DIR
│   ├── database/
│   │   ├── database.db
│   │   ├── database.db-wal  newest changes, while the server runs
│   │   └── database.db-shm
│   ├── cover_art/
│   ├── encoded_cache/       transcoded streams (ENCODED_CACHE_SIZE_GB)
│   ├── default_cache/       the admin's pre-encoded tracks
│   └── osml.lock
├── music/                   MUSIC_LIBRARY_DIR: one folder per user, music/<folder>/
├── import/                  IMPORT_DIR: the master admin's import folder
└── import-users/            USER_IMPORT_DIR: one import folder per user, import-users/<folder>/
```

- The import, user-import and music folders must not be the same or inside each other, and the data folder must not be inside any of them. Otherwise the server refuses to start with `<name_a> (<path>) and <name_b> (<path>) must not overlap`.
- A user's `<folder>` is shown by `users list`. It is the username in lower case, with `-2`, `-3`, ... added when that name is taken or reserved.
- At start the server creates `import-users/` and an import folder for every user, the admin included. A folder made in advance as `import-users/<name>/` is used by the user with that folder name when they sign up (letter case ignored).
- `.staging/`, `.uploads/`, `.deleting/` and `.import-unpack/` at the top of `music/` are the server's working folders. `.import-unpack/` holds archives from import folders while they are unpacked and is emptied at each start.
- `.server-mark` in `music/` and in `import-users/` is the server's proof that the right disk is there; see [The music disk](#the-music-disk).

### The music disk

The server wrote one random value into both `.server-mark` files and keeps the same value in its database. While a mark is missing or different (the disk is not mounted, or another disk is at that path), it deletes no account and stops a deletion under way: it says so in its log, naming the mark, at each start and when it first meets the problem while removing an account, and `users delete` refuses. Deleting an account would otherwise leave its music behind without an owner.

The log line looks like this (it names each mark and what is wrong with it):

```text
ERROR:    Account deletion is stopped: the mark file .server-mark in the music folder (MUSIC_LIBRARY_DIR) is missing. Check that the music disk is mounted. If the music was moved on purpose, stop the server and run `library write-marks`.
```

**If you did not move the music, do not write new marks:** mount the right disk. The command marks whatever is at the path, also an empty folder, and the message stops while the music is still missing.

After moving the music to another disk or folder on purpose, without Docker:

1. If a folder's path changed, set it, then start the server once.
2. Stop the server.
3. Check that the music is really there (`music/` holds the users' folders), then write the marks:

   ```sh
   uv run python -m app.cli library write-marks
   ```

4. Start the server.

With Docker: for a new files folder, first set `OSML_FILES_DIR` in `.env` and run `docker compose up -d`. Check that the music is there, then, in `backend/docker/`:

```sh
docker compose stop
docker compose run --rm osml osml-admin library write-marks
docker compose start
```

### Backups and the database files

Every database change is flushed to disk before the server confirms it (SQLite `synchronous=FULL`, with `F_FULLFSYNC` on macOS). A drive that reports a flush it has not done can still lose changes.

- Never delete `database.db-wal` or `database.db-shm`, also not after a crash.
- Copy the database only while the server is stopped and no admin command is running.
- After a clean stop, `database.db` holds everything and the `-wal` file is gone or empty.
- A `-wal` file that is not empty after a stop holds changes `database.db` does not. Copy all three files together, or start and stop the server first.

## Import folders

Drop audio (`.mp3`, `.wav`, `.flac`, `.m4a`) or archives (`.zip`, `.rar`, `.tar`, `.tar.gz`) into `import/` (the master admin) or `import-users/<folder>/` (each user). Each file becomes a track in that user's library.

**When.**

- A new file is picked up when the system reports it, or within about a minute otherwise.
- It is imported once its size and modification time have not changed for 2 seconds.
- A file imported during a pause in its copy is checked again 30 seconds later; if it changed, its duration, bitrate and codec are read again.

**What is ignored.**

- Files directly in `import-users/`, folders no user owns, folders of a user being deleted, and anything under a folder whose name starts with `.`. The log names each such place once per run at WARNING.
- Files that are neither supported audio nor an archive (`cover.jpg`, `.cue`, `.txt`): left in place, not logged.
- Files inside an archive that are not audio.

**What happens to each file.** `<file>` is its path inside the import folder, `<id>` the user's id.

| Outcome | Where the file goes | Log line |
| --- | --- | --- |
| Imported | Moved into the library. An archive is deleted once every audio file in it is imported. | |
| Refused for its content (a duplicate, a failed audio check) | `.imported/` in its import folder | `<file> of user <id> was not imported (<reason>) and was moved to .imported/.` |
| An archive with a refused track, with no audio, or with audio the server does not import | `.imported/` | a WARNING for audio the server does not import |
| Could not be moved to `.imported/` | Stays; tried again at the next start | `import failed: <file> of user <id> (<reason>)` |
| A problem outside the file (`ffprobe` missing or too slow, a busy database, a failed move) | Stays; tried again every 10 minutes while unchanged, at the next start, or when it changes | `import failed: <file> of user <id> (tool_unavailable)`, or `archive kept: <file> of user <id> (<reason>)` for an archive |

- Moving a file back out of `.imported/` imports it again.
- The "stays" lines are logged when the file first waits and when it changes, not at every try.
- An archive still being copied waits until it is complete. A finished archive is unpacked once.
- A RAR written without its end block (RAR before 3.0, or `-en`) is never imported.
- The audio check trusts the `.flac` extension: a text file named `.flac` is imported as a track with empty tags that cannot play.

## Admin tool

Run from `backend/`, so it reads the same `.env` as the server. `--help` describes every group and command.

```sh
uv run python -m app.cli users list
uv run python -m app.cli users reset-password NAME
uv run python -m app.cli users disable NAME
uv run python -m app.cli users enable NAME
uv run python -m app.cli users set-storage-limit NAME SIZE|none|default
uv run python -m app.cli users delete NAME
uv run python -m app.cli library check [NAME]
uv run python -m app.cli library write-marks
uv run python -m app.cli work status
uv run python -m app.cli lastfm purge
```

| Command | What it does | While the server runs |
| --- | --- | --- |
| `users list` | One line per user: `id`, `username`, `role`, `folder`, `created`, `disabled`, `deleting`, `tracks`, `library_bytes`, `library_sizes_unknown`, `waiting_bytes`, `limit_bytes` (bytes or `none`), `limit_source` (`user` or `default`) | yes |
| `users reset-password` | Asks `New password:` and `Repeat new password:` (8 to 1024 characters), ends the user's sessions | yes |
| `users disable` / `enable` | Blocks login and ends the user's sessions / lifts the block | yes |
| `users set-storage-limit` | Sets one user's own limit, or `default` to follow `STORAGE_LIMIT_DEFAULT_BYTES` | yes |
| `users delete` | Deletes a user and all their data | **no** |
| `library check` | Compares music folders with tracks; writes nothing | yes |
| `library write-marks` | Writes new `.server-mark` files (see [The music disk](#the-music-disk)) | **no** |
| `work status` | Prints the background work waiting, the work pool's budget and the age of the figures; writes nothing | yes |
| `lastfm purge` | Deletes all Last.fm data (see [Purging Last.fm data](#7-purging-lastfm-data)) | **no** |

Exit codes: `0` done, `1` refused or failed, `2` bad usage or refused settings.

- `reset-password`, `disable`, `enable` and `delete` refuse the master admin: `NAME is the master admin; it is managed through .env`.
- `users list` and `set-storage-limit` show the default limit as the command reads it from the settings. The running server uses a changed default only after a restart.

### `users set-storage-limit`

- The value is a size such as `200G`, `1.5T` or `750M` (K, M, G and T are powers of 1024), `none` for no limit, or `default`. It works for the master admin too.
- It prints `NAME: limit L, B in the library, W waiting`.
- While some tracks have no recorded size, it prints `NAME: limit L, at least B in the library (N tracks of unknown size), W waiting`.

### `users delete`

1. Stop the server. While another OSML process holds the data folder, it refuses with `Another OSML process is using this data folder (it holds <path>): ... nothing was deleted.`
2. Run it. It prints `NAME: N tracks, B bytes in <folder>` and asks `Type the username (NAME) to delete it and all its data:`.
3. It removes the user's music folder, import folder, database rows, sessions and cached encodings.

An account its owner has deleted is listed as `deleted:<id>` until the running server has removed it (see [After an account is deleted](#after-an-account-is-deleted)). `users delete deleted:<id>` finishes it too, with the server stopped.

It refuses while a `.server-mark` file is missing or different (see [The music disk](#the-music-disk)), and when its music, import or user-import folder differs from the one the server recorded at its last start, or when that record cannot be read (`could not read the server's recorded folders ...; nothing was deleted`). An interrupted delete finishes when you run it again or at the next server start.

### `library check`

Checks one user's music folder, or every user's without `NAME`. Like `delete`, it refuses folders other than the ones the server recorded. It prints one line per finding, paths relative to the user's folder, then one summary line per user:

| Line | Meaning |
| --- | --- |
| `NAME<TAB>unused<TAB>path` | A file no track uses |
| `NAME<TAB>missing<TAB>path` | A track whose file is missing |
| `NAME<TAB>unreadable<TAB>path` | A folder or file it could not read |
| `NAME<TAB>link<TAB>path` | A symbolic link; it is not followed, and what it points at is not checked |
| `NAME: not checked: ...` | The user's folder is a link, outside the music folder, unreadable, or the user is being deleted |
| `NAME: files no track uses: not checked` | The user has a track stored outside their folder, through a link, or under an unreadable folder, so no unused list is made for them |
| `Files no track uses are not listed in this run: ...` | A track's path could not be followed (a link loop, an unreadable folder); no unused list for anyone |

- It runs beside the server, so a file imported or removed during the check can be listed. Run it again before acting on a finding.
- A file changed in the last minute is not listed yet; a later run lists it.
- A file any track reaches, also through a link or a hard link, is never listed as unused.
- A folder mounted a second time over the network can make its files show as unused.
- Exit code `0` only when every user was checked in full and nothing was left out; otherwise `1`.

## Settings

- Every setting is read once, at start, from the environment or `backend/.env`.
- An invalid value stops the server and every admin command with an error that names the setting. The `LASTFM_*` settings never stop the server (see [point 1](#1-register-a-lastfm-api-account-and-configure-the-server) of the Last.fm guide).
- A line in `.env` naming a setting the server does not know stops the server and every admin command with an error that names it; the same name in the environment is ignored.
- Units are in the name: `_S` seconds, `_BYTES` bytes, `_GB` gigabytes.

### Folders

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `APP_DATA_DIR` | `./data` | a folder | Database, caches, cover art, `osml.lock` |
| `MUSIC_LIBRARY_DIR` | `./music` | a folder | The library, one folder per user |
| `IMPORT_DIR` | `./import` | a folder | The master admin's import folder |
| `USER_IMPORT_DIR` | `./import-users` | a folder | One import folder per user |

Each path is made absolute at start. See [Where things live on disk](#where-things-live-on-disk).

### Master admin and signup

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `OSML_ADMIN_USERNAME` | unset | 3-32 ASCII letters, digits, `_`, `-`; not starting with `-` | The master admin's username. Required. |
| `OSML_ADMIN_PASSWORD` | unset | 8 to 1024 characters | The master admin's password. This or the file, not both. |
| `OSML_ADMIN_PASSWORD_FILE` | unset | full path to a file | A file holding the password |
| `OSML_SIGNUP_ENABLED` | `true` | `true`, `false` | Whether the app may create accounts |
| `OSML_MAX_USERS` | `25` | whole number, at least 0 | Signup stops at this many users; the admin, disabled users and users being deleted count |
| `OSML_INSECURE_FAST_PASSWORD_HASHING` | `false` | `true`, `false` | Test suite only: weak, fast password hashing, with a warning at every start. Never on a real server. |

### Storage and uploads

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `STORAGE_LIMIT_DEFAULT_BYTES` | `107374182400` (100 GiB) | a size of at least 1 byte (`200G`, `1.5T`) or `none` | The storage limit of each user without one of their own. See [Storage limit](#storage-limit). |
| `STORAGE_FREE_SPACE_FLOOR_BYTES` | `268435456` (256 MiB) | at least 0 | Free disk space the server keeps back |
| `UPLOAD_MAX_FILES_PER_BATCH` | `100` | at least 1 | Most files in one upload batch |
| `UPLOAD_MAX_FILE_BYTES` | unset: no limit | at least 1 | Largest file accepted |
| `UPLOAD_MAX_BATCH_BYTES` | `2147483648` (2 GiB) | at least 1 | Most bytes in one upload batch |
| `UPLOAD_MAX_RECEIVES_PER_DEVICE` | `4` | at least 1 | Transfers at once from one sign-in |
| `ARCHIVE_MAX_ENTRIES` | `100000` | at least 1 | Most entries in one archive, uploaded or in an import folder |
| `ARCHIVE_MAX_COMPRESSION_RATIO` | `100` | at least 1 | An archive whose members, alone or together, unpack to more than this many times its size is refused |
| `UPLOAD_STAGE_EXPIRY_S` | `604800` (7 days) | at least 1 | An unconfirmed upload waiting for review expires after this long without progress |
| `UPLOAD_STAGE_EXPIRY_GRACE_S` | `86400` (1 day) | at least 0 | After the server was down this long, nothing expires until it has run this long again |
| `UPLOAD_RETENTION_S` | `2592000` (30 days) | at least 1 | Records of ended batches and their items are deleted after this long |
| `UPLOAD_JANITOR_INTERVAL_S` | `3600` | at least 1 | Time between the passes that expire and clean uploads |

Archives have no limit on unpacked size or number of audio files.

### Streaming and playback

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `DEFAULT_STREAMING_QUALITY` | `original` | `original`, `320`, `256`, `192`, `128` (AAC kbps) | The admin's streaming quality on the first start, and the fallback when the stored value is invalid. The admin's setting in the app wins afterwards. |
| `ENCODED_CACHE_SIZE_GB` | `5.0` | above 0 | Size of the cache of transcoded streams |
| `ENCODED_CACHE_PREFETCH_WORKERS` | unset: `min(4, the work pool's hard maximum)` | at least 1 | Playback prefetch threads |
| `PREFETCH_LOOKAHEAD` | `20` | whole number | How many tracks ahead playback prefetches |

The admin's tracks are pre-encoded at the admin's streaming quality as they are imported; with `original` nothing is pre-encoded. Other users' tracks are never pre-encoded.

### Deleting tracks

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `LIBRARY_DELETE_ENABLED` | `false` | `true`, `false` | `true` lets users delete tracks from the server in the app. While `false`, the server refuses and tells the app deleting is off. |
| `ENABLE_DELETION_WORKER` | `true` | `true`, `false` | Carries out accepted deletions; off leaves them pending until a start with it on |
| `DELETION_JANITOR_INTERVAL_S` | `3600` | at least 1 | Time between retries of pending clean-ups after deletions |

### Background workers

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `ENABLE_FILE_WATCHER` | `true` | `true`, `false` | Off: the import folders are not watched or scanned, so nothing is imported from them |
| `ENABLE_UPLOAD_VALIDATION_WORKER` | `true` | `true`, `false` | Checks received uploads and finds duplicates; off leaves them validating |
| `ENABLE_UPLOAD_COMMIT_WORKER` | `true` | `true`, `false` | Commits accepted uploads to the library; off leaves them committing |
| `ENABLE_UPLOAD_JANITOR` | `true` | `true`, `false` | Off: nothing expires, and ended uploads are cleaned only at the next start |
| `ENABLE_IDENTITY_WORKER` | `true` | `true`, `false` | The background scan that computes each track's audio hash and fingerprint and finds duplicates; off stops it |

### Work pool

The work pool runs the background jobs: checking and importing uploads, import folders, and audio identity. `uv run python -m app.cli work status` shows its figures.

Its budget follows playback and the machine's load: down to zero while someone plays a track that needs transcoding or the machine is busy, back up when it is quiet.

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `WORK_POOL_MAX_SLOTS` | the usable cores | at least 1 | The hard maximum. Set it when the server may use fewer cores than it sees and the control group's quota cannot be read. |
| `WORK_POOL_SLOTS` | the hard maximum minus one, at least 1 | at least 1 | The base budget. A value above the hard maximum is lowered to it at start, with a warning. |
| `WORK_POOL_ADAPTIVE` | `true` | `true`, `false` | `false` keeps the budget at its base, for a host where the load probe misbehaves |
| `WORK_BACKLOG_INTERACTIVE_AGE_S` | `900` | at least 60 | Age of the oldest waiting interactive job at which the server logs a `work backlog` WARNING |
| `WORK_BACKLOG_BULK_AGE_S` | `86400` | at least 60 | The same, for bulk jobs |
| `WORK_BACKLOG_MAINTENANCE_AGE_S` | `604800` | at least 60 | The same, for maintenance jobs |

### Duplicate detection

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `AUDIO_FINGERPRINT_BACKEND` | `auto` | `auto`, `fpcalc`, `ffmpeg`, `off` | `auto` uses `fpcalc` when found, otherwise none. `ffmpeg` and `off` mean no fingerprinting. |
| `FPCALC_PATH` | unset | path to `fpcalc` | Used as given; empty counts as unset |
| `FPCALC_TIMEOUT_S` | `60.0` | above 0 | How long one `fpcalc` run may take |
| `FP_MAX_OFFSET` | `24` | at least 0 | Largest shift searched between two fingerprints |
| `FP_MIN_OVERLAP` | `120` | at least 1, at most `FP_MIN_ITEMS` | Fewest items two fingerprints must overlap to be compared |
| `FP_MIN_ITEMS` | `120` | at least 1 | Fewest items a fingerprint needs to be compared |
| `FP_MIN_DIVERSITY` | `0.15` | 0 to 1 | Share of distinct keys below which a fingerprint counts as low in information |
| `FP_STRONG` | `0.90` | above 0, up to 1 | Score from which two tracks are a strong match |
| `FP_POSSIBLE` | `0.70` | above 0, up to `FP_STRONG` | Score from which two tracks are a possible match |
| `FP_DURATION_TOLERANCE_S` | `7.0` | at least 0 | How far apart two durations may be, in seconds |
| `FP_DURATION_TOLERANCE_FRAC` | `0.02` | at least 0 | How far apart two durations may be, as a share of the longer |

`FP_*` counts are fingerprint items: `fpcalc` gives about 8 per second.

### Last.fm

See [Last.fm scrobbling](#lastfm-scrobbling-operator-guide).

| Setting | Default | Values | What it does |
| --- | --- | --- | --- |
| `LASTFM_ENABLED` | `false` | `true`, `false` | The switch. An unreadable value counts as `false` and is logged. |
| `LASTFM_API_KEY` | unset | 32 characters | Your API key |
| `LASTFM_API_SECRET` | unset | non-empty | Your shared secret |
| `LASTFM_CREDENTIAL_KEY` | unset | a Fernet key | Encrypts users' session keys in the database |
| `LASTFM_API_KEY_FILE` | unset | full path to a file | The file variant of `LASTFM_API_KEY` |
| `LASTFM_API_SECRET_FILE` | unset | full path to a file | The file variant of `LASTFM_API_SECRET` |
| `LASTFM_CREDENTIAL_KEY_FILE` | unset | full path to a file | The file variant of `LASTFM_CREDENTIAL_KEY` |
| `LASTFM_SETTLE_DELAY_S` | `60` | 0-3600 | How long a user's oldest unsent scrobble waits before their batch is sent |
| `LASTFM_MIN_REQUEST_GAP_S` | `5` | 1-30 | Shortest pause between two requests to Last.fm, server-wide |
| `LASTFM_APP_NAME` | unset | up to 100 characters, no control, format or line-break characters | The application name you registered on Last.fm, shown on the app's consent screen |
| `ENABLE_LASTFM_SENDER` | `true` | `true`, `false` | For tests: off queues listens without sending them. Leave it on. |

## Last.fm scrobbling (operator guide)

Scrobbling is off unless you switch it on. When it is on, each user can connect their own Last.fm account in the app (Settings → Library tools → Integrations), and their listens are sent to it through your API key. Read this whole section before you switch it on.

### 1. Register a Last.fm API account and configure the server

1. Create an API account at <https://www.last.fm/api/account/create> (free). The application name you enter is what your users see when they approve OSML on last.fm. Leave the callback URL blank. You receive an API key and a shared secret.
2. Generate the key that encrypts users' session keys in the database:

   ```sh
   uv run python -c "from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())"
   ```

3. Put the API key, the shared secret and that key each in a file of its own (`chmod 600`), and set in `.env`:

   | Setting | Default | Set it to |
   | --- | --- | --- |
   | `LASTFM_ENABLED` | `false` | `true` |
   | `LASTFM_API_KEY_FILE` | none | the file holding the API key (or `LASTFM_API_KEY`) |
   | `LASTFM_API_SECRET_FILE` | none | the file holding the shared secret (or `LASTFM_API_SECRET`) |
   | `LASTFM_CREDENTIAL_KEY_FILE` | none | the file holding the Fernet key (or `LASTFM_CREDENTIAL_KEY`) |
   | `LASTFM_APP_NAME` | none | the same name you registered on Last.fm |

   `LASTFM_SETTLE_DELAY_S` and `LASTFM_MIN_REQUEST_GAP_S` can stay at their defaults (see [Settings](#lastfm)).

4. Restart the server.

- **Put the secrets in the `_FILE` variants:** a misspelt setting name in `.env` stops the server with an error that prints the line's value. Set a value or its file, not both.
- With `LASTFM_APP_NAME` unset, the consent screen describes the application without naming it; a different name shows the wrong name. An invalid name is ignored with a warning.
- No Last.fm value stops the server. An unreadable `LASTFM_ENABLED` counts as `false`; other wrong values, except the name, stop scrobbling (see point 5).
- The server ignores proxy settings (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`) for Last.fm, so a server that reaches the internet only through an HTTP proxy cannot scrobble.

### 2. You accept Last.fm's API terms

You, the operator, are the party who accepts Last.fm's [API Terms of Service](https://www.last.fm/api/tos), which include its site terms and privacy policy. In particular:

- Non-commercial use only (clause 3).
- No publicity about using Last.fm without its written consent (clause 8.2).
- Follow the data-protection law that applies to you, and do not move the data across borders without the consents that requires (clauses 2.3 to 2.5).
- Keep privacy at least as strict as Last.fm's own policy (clause 2.8).
- Never use the data to identify or contact a user (clause 5.1.6).
- You indemnify Last.fm (clause 5.3).

OSML shows no Last.fm logo; the app's text credit links to last.fm. Pages with Last.fm data are shown only to signed-in users.

### 3. Limits

Clause 4.4 applies to you:

- Do not lower the request gap (`LASTFM_MIN_REQUEST_GAP_S`) after a rate limit.
- Do not share one API key across servers.
- Do not register a new key to get past a suspension.

If you need more, write to `partners@last.fm`.

### 4. Open signup

Any signed-in user can connect a Last.fm account and scrobble through your key, and OSML takes the app's word for what was played. **Set `OSML_SIGNUP_ENABLED=false` when Last.fm is on.**

### 5. When scrobbling stops

The server's Last.fm state is `off`, `running` or `stopped`.

- It becomes `stopped` when the configuration is invalid, when Last.fm rejects the API key (error 10) or reports it suspended (error 26), or after ten scrobble requests in a row are rejected.
- Users see "Scrobbling is stopped on this server. Ask whoever runs it." The cause is logged once at ERROR in the server log; for a wrong setting, the log names the setting.
- A restart tries again and applies a fixed configuration.
- Connected users' listens keep queuing while scrobbling is `stopped`. When it runs again, listens older than 14 days are dropped and the rest are sent. When a Last.fm setting is wrong, the queue is not cleaned up until you restart the server with correct settings.
- **After a suspension, set `LASTFM_ENABLED=false` until Last.fm reinstates the key:** a restart alone sends one more request with it.

### 6. Replacing the encryption key

- Replacing `LASTFM_CREDENTIAL_KEY` makes every user reconnect. Their listens until they reconnect are not sent.
- It does not disarm a session key that already leaked: with your API key and secret, that key works until its user removes the application under Last.fm settings → Applications.

### 7. Purging Last.fm data

When the terms require it (for example when your agreement with Last.fm ends, clause 9.3), switch the integration off first (`LASTFM_ENABLED=false`), stop the server, then run the purge and type `purge` when asked:

```sh
uv run python -m app.cli lastfm purge
```

- It deletes every user's Last.fm connection and queued or recorded scrobbles, and compacts the database file so they cannot be read back. Listening history stays.
- It works with or without the Last.fm settings, and refuses while another OSML process holds the data folder (`... nothing was purged.`).
- It cannot reach copies outside the database: your backups, your logs, and the settings themselves (the API key, secret and encryption key). Delete those yourself.
- `LASTFM_ENABLED=false` alone only pauses scrobbling; it deletes nothing.

### 8. Backups

The database holds Last.fm usernames and encrypted session keys. Keep `LASTFM_CREDENTIAL_KEY` out of the same backup: without the key, the database reveals usernames and nothing usable; with it, the session keys can be decrypted.

## What the server keeps, and for how long

| What | Kept | Setting |
| --- | --- | --- |
| Ended upload batches and their items | 30 days after the batch ends | `UPLOAD_RETENTION_S` |
| Unconfirmed uploads waiting for review | 7 days without progress; after the server was down a day or more, nothing expires until it has run a day again | `UPLOAD_STAGE_EXPIRY_S`, `UPLOAD_STAGE_EXPIRY_GRACE_S` |
| Records of uploaded files | As long as their track | |
| Records of sent scrobbles | 30 days; not cleaned up while a Last.fm setting is wrong | |
| Listens queued while scrobbling is `stopped` | Sent when it runs again; those older than 14 days by then are dropped | |
| Deletion receipts and deletion jobs | Until their account is deleted | |
| The latest work figures, shown by `work status` | One record, overwritten each time the work is measured | |

### After an account is deleted

- Signing in ends at once on every device and the username is free. The running server then removes the files, the database rows and the covers.
- The account's import folder is emptied once. Files put there afterwards stay. Until the empty user row below is gone, the folder name stays reserved: a new person with the same username gets a folder with a number added (`<name>-2`), and files in `import-users/<name>/` are not imported for them.
- An empty user row stays for about 15 minutes, while the server looks again for anything written late. It counts toward `OSML_MAX_USERS`. A restart removes it at once.
- While the music disk is not there, nothing is removed; removal goes on when it is back.
- If a folder turns out to be a link, or to overlap another user's, the account stays closed and its files stay. The server's log says why.

### Backups and the request log: at most 30 days

If others use your server, keep backups and the request log no longer than 30 days: both still hold the data of a deleted account. The server deletes neither; that is your job.

**Backups:** delete every copy older than 30 days, of the database (`osml-data.tar.gz`, or the data folder) and of the music folders. A `restore-old`, `restore-old.part`, `restore-new` or `restore-new.part` folder left by [a restore](#backup-and-restore) is a copy too.

**Request log:** one line per request, with the caller's network address.

| How the server runs | Where the log is | To keep at most 30 days |
| --- | --- | --- |
| `uv run uvicorn ...` | The command's output: the server writes no log file. It is wherever you send it (the terminal, a file, your service manager's log). The lines carry no time of their own. | Delete it there. |
| Docker | `docker compose logs` (`-t` shows the times). Rotated by size (3 files of 10 MB), not by age. | At least every 30 days, run `docker compose up -d --force-recreate` in `backend/docker/`: the new container starts with an empty log. |

## Tests

```sh
uv run pytest                       # everything, one worker per CPU (-n auto)
uv run pytest -n 2                  # a fixed worker count, for timing comparisons
uv run pytest -q -n 0 tests/test_x.py   # a few files, serially
uv run pytest -m "not integration"  # unit tests only
uv run pytest -m integration        # tests that need a real tool or a real child process
```

| Marker | Runs when |
| --- | --- |
| `requires_ffmpeg`, `requires_fpcalc` | the tool is on `PATH`; otherwise skipped, and the skip reason names it |
| `integration` | always; `-m integration` selects only these (real tools, real child processes) |
| `large_archive` | `OSML_LARGE_ARCHIVE=1` is set (archives of 100,000 entries; a 5,000-entry sibling always runs) |
| `requires_chmod_denial` | `chmod` can take access away: not as root, not on a file system that ignores mode bits |
| `real_sqlite_durability` | always, with the server's own SQLite durability; other tests run with `synchronous=OFF` |

- The case-rename tests need a temporary folder that ignores letter case (macOS default) or one that does not (Linux default); for the other kind, point `--basetemp` at a new folder on such a volume.
- A killed run can leave `osml-tests-import-*`, `osml-chmod-probe-*` and `osml-replace-matrix-*` folders in the system temporary folder.
