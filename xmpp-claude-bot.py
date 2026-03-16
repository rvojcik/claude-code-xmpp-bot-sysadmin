#!/usr/bin/env python3
"""XMPP Claude Bot with OMEMO encryption - powered by Claude Code CLI."""

import io
import os
import sys
import re
import logging
import asyncio
import json
import mimetypes
from pathlib import Path
from typing import Dict, FrozenSet, Optional, Set, Tuple
from urllib.parse import urlparse, urlunparse

from cryptography.hazmat.primitives.ciphers.aead import AESGCM

import slixmpp
from slixmpp import JID
from slixmpp.plugins import register_plugin

from omemo.storage import Just, Maybe, Nothing, Storage
from omemo.types import DeviceInformation, JSONType

from slixmpp_omemo import TrustLevel, XEP_0384

logging.basicConfig(level=logging.INFO, format='%(asctime)s %(levelname)s %(message)s')
log = logging.getLogger(__name__)

BOT_JID = os.environ["BOT_JID"]
BOT_PASSWORD = os.environ["BOT_PASSWORD"]
XMPP_SERVER = os.environ["XMPP_SERVER"]
ALLOWED_JID = os.environ["ALLOWED_JID"]
CLAUDE_CMD = os.environ.get("CLAUDE_CMD", os.path.expanduser("~/.local/bin/claude"))
OMEMO_DATA_PATH = os.environ.get("OMEMO_DATA_PATH", os.path.expanduser("~/.local/share/claude-xmpp-bot/omemo.json"))
TASK_SPOOL_DIR = os.environ.get("TASK_SPOOL_DIR", os.path.expanduser("~/.local/share/claude-xmpp-bot/tasks"))
TASK_POLL_INTERVAL = int(os.environ.get("TASK_POLL_INTERVAL", "10"))

# Ensure data directories exist
os.makedirs(os.path.dirname(OMEMO_DATA_PATH), exist_ok=True)
os.makedirs(TASK_SPOOL_DIR, exist_ok=True)

# Track session IDs per user for conversation continuity
sessions: dict[str, str] = {}


# ── Storage Implementation ──────────────────────────────────────────

class StorageImpl(Storage):
    """JSON file-based OMEMO storage."""

    def __init__(self, json_file_path: Path) -> None:
        super().__init__()
        self.__json_file_path = json_file_path
        self.__data: Dict[str, JSONType] = {}
        try:
            with open(self.__json_file_path, encoding="utf8") as f:
                self.__data = json.load(f)
        except Exception:
            pass

    async def _load(self, key: str) -> Maybe[JSONType]:
        if key in self.__data:
            return Just(self.__data[key])
        return Nothing()

    async def _store(self, key: str, value: JSONType) -> None:
        self.__data[key] = value
        with open(self.__json_file_path, "w", encoding="utf8") as f:
            json.dump(self.__data, f)

    async def _delete(self, key: str) -> None:
        self.__data.pop(key, None)
        with open(self.__json_file_path, "w", encoding="utf8") as f:
            json.dump(self.__data, f)


# ── OMEMO Plugin Implementation ────────────────────────────────────

class XEP_0384Impl(XEP_0384):
    default_config = {
        "fallback_message": "This message is OMEMO encrypted.",
        "json_file_path": None,
    }

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.__storage: Storage

    def plugin_init(self) -> None:
        if not self.json_file_path:
            raise Exception("JSON file path not specified for OMEMO storage.")
        self.__storage = StorageImpl(Path(self.json_file_path))
        super().plugin_init()

    @property
    def storage(self) -> Storage:
        return self.__storage

    @property
    def _btbv_enabled(self) -> bool:
        return True  # Blind Trust Before Verification — auto-trust new devices

    async def _devices_blindly_trusted(
        self, blindly_trusted: FrozenSet[DeviceInformation], identifier: Optional[str]
    ) -> None:
        log.info("Blindly trusted devices: %s", [d.bare_jid for d in blindly_trusted])

    async def _prompt_manual_trust(
        self, manually_trusted: FrozenSet[DeviceInformation], identifier: Optional[str]
    ) -> None:
        # Auto-trust for bot use — trust all devices
        session_manager = await self.get_session_manager()
        for device in manually_trusted:
            await session_manager.set_trust(
                device.bare_jid,
                device.identity_key,
                TrustLevel.TRUSTED.value,
            )
            log.info("Auto-trusted device: %s", device.bare_jid)


register_plugin(XEP_0384Impl)


# ── Claude Code Integration ─────────────────────────────────────────

CLAUDE_SYSTEM_PROMPT = (
    "You are chatting with a user via XMPP. You have access to the filesystem under $HOME. "
    "When the user asks you to send/share a file, include the marker [SENDFILE:/absolute/path/to/file] "
    "in your response. The bot will upload and send it as an XMPP file attachment. "
    "You can include multiple [SENDFILE:...] markers. You can also include a text message alongside them. "
    "Example: 'Here is the file you requested [SENDFILE:/path/to/Downloads/report.pdf]'"
)


async def ask_claude(message: str, session_id: str | None = None) -> Tuple[str, str]:
    """Send a message to Claude Code CLI and return (response, session_id)."""
    cmd = [
        CLAUDE_CMD, "-p",
        "--output-format", "json",
        "--model", "sonnet",
        "--permission-mode", "bypassPermissions",
        "--dangerously-skip-permissions",
        "--add-dir", "/home/wire",
        "--no-chrome",
        "--append-system-prompt", CLAUDE_SYSTEM_PROMPT,
    ]
    if session_id:
        cmd.extend(["--resume", session_id])

    cmd.append(message)

    proc = await asyncio.create_subprocess_exec(
        *cmd,
        stdout=asyncio.subprocess.PIPE,
        stderr=asyncio.subprocess.PIPE,
    )
    stdout, stderr = await asyncio.wait_for(proc.communicate(), timeout=120)

    if proc.returncode != 0:
        err = stderr.decode().strip()
        log.error("Claude CLI error (rc=%d): %s", proc.returncode, err)
        return f"Error: {err[:500]}", session_id or ""

    try:
        data = json.loads(stdout.decode())
        reply = data.get("result", stdout.decode().strip())
        new_session_id = data.get("session_id", session_id or "")
        return reply, new_session_id
    except json.JSONDecodeError:
        return stdout.decode().strip(), session_id or ""


# ── XMPP Bot ────────────────────────────────────────────────────────

class ClaudeBot(slixmpp.ClientXMPP):
    def __init__(self):
        super().__init__(BOT_JID, BOT_PASSWORD)

        self._task_watcher_running = False

        self.add_event_handler("session_start", self.on_start)
        self.add_event_handler("message", self.on_message)

        self.register_plugin("xep_0030")  # Service Discovery
        self.register_plugin("xep_0066")  # Out of Band Data (file URLs)
        self.register_plugin("xep_0128")  # Service Discovery Extensions
        self.register_plugin("xep_0199")  # Ping
        self.register_plugin("xep_0363")  # HTTP File Upload
        self.register_plugin("xep_0380")  # Explicit Message Encryption
        self.register_plugin(
            "xep_0384",
            {"json_file_path": OMEMO_DATA_PATH},
            module=sys.modules[__name__],
        )

    async def on_start(self, event):
        self.reconnect_delay = RECONNECT_DELAY_INITIAL
        self.send_presence(pshow="chat", pstatus="Claude AI Bot (OMEMO enabled)")
        await self.get_roster()
        log.info("Bot connected and ready as %s (OMEMO enabled)", BOT_JID)

        # Wait for OMEMO initialization
        try:
            await asyncio.wait_for(
                self.event("omemo_initialized", timeout=30),
                timeout=30
            )
        except (asyncio.TimeoutError, Exception):
            log.warning("OMEMO init timeout — continuing anyway")

        # Send greeting (try encrypted, fall back to plain)
        await self.send_encrypted_or_plain(
            ALLOWED_JID,
            "Hey! I'm online and ready to chat (OMEMO encryption enabled)."
        )

        # Start task spool watcher (only once)
        if not self._task_watcher_running:
            self._task_watcher_running = True
            asyncio.ensure_future(self.watch_task_spool())

    async def watch_task_spool(self):
        """Poll the task spool directory for .task files and process them."""
        log.info("Task spool watcher started: %s", TASK_SPOOL_DIR)
        while True:
            try:
                spool = Path(TASK_SPOOL_DIR)
                for task_file in sorted(spool.glob("*.task")):
                    await self.process_task(task_file)
            except Exception as e:
                log.error("Task spool error: %s", e)
            await asyncio.sleep(TASK_POLL_INTERVAL)

    async def process_task(self, task_file: Path):
        """Read a task file, run it through Claude, send result via XMPP."""
        log.info("Processing task: %s", task_file.name)
        try:
            instruction = task_file.read_text().strip()
            if not instruction:
                log.warning("Empty task file: %s", task_file.name)
                task_file.unlink()
                return

            # Use a dedicated session for scheduled tasks
            session_id = sessions.get("_scheduled_tasks")
            reply, new_session_id = await ask_claude(instruction, session_id)
            sessions["_scheduled_tasks"] = new_session_id

            # Handle file markers in response
            file_markers = re.findall(r'\[SENDFILE:(.*?)\]', reply)
            if file_markers:
                clean_reply = re.sub(r'\[SENDFILE:.*?\]\s*', '', reply).strip()
                if clean_reply:
                    await self.send_encrypted_or_plain(ALLOWED_JID, f"[Scheduled] {clean_reply}")
                for fpath in file_markers:
                    try:
                        await self.send_file(ALLOWED_JID, fpath.strip())
                    except Exception as fe:
                        await self.send_encrypted_or_plain(ALLOWED_JID, f"Failed to send file {fpath}: {fe}")
            else:
                await self.send_encrypted_or_plain(ALLOWED_JID, f"[Scheduled] {reply}")

            log.info("Task completed: %s", task_file.name)
        except asyncio.TimeoutError:
            await self.send_encrypted_or_plain(ALLOWED_JID, f"[Scheduled] Task timed out: {task_file.name}")
        except Exception as e:
            log.error("Task failed (%s): %s", task_file.name, e)
            await self.send_encrypted_or_plain(ALLOWED_JID, f"[Scheduled] Task failed: {e}")
        finally:
            task_file.unlink(missing_ok=True)

    async def send_encrypted_or_plain(self, to_jid: str, body: str):
        """Try to send OMEMO-encrypted, fall back to plaintext."""
        try:
            xep_0384: XEP_0384 = self["xep_0384"]
            msg = self.make_message(mto=to_jid, mtype="chat")
            msg["body"] = body

            messages, errors = await xep_0384.encrypt_message(msg, {JID(to_jid)})
            if errors:
                log.warning("OMEMO encryption errors: %s", errors)

            for namespace, encrypted_msg in messages.items():
                encrypted_msg["eme"]["namespace"] = namespace
                encrypted_msg["eme"]["name"] = self["xep_0380"].mechanisms.get(namespace, "OMEMO")
                encrypted_msg.send()
                log.info("Sent OMEMO-encrypted message to %s (ns: %s)", to_jid, namespace)
                return

            # No encrypted messages produced — fall back
            raise Exception("No encrypted messages produced")
        except Exception as e:
            log.warning("OMEMO encryption failed (%s), sending plaintext", e)
            self.send_message(mto=to_jid, mbody=body, mtype="chat")

    async def send_file(self, to_jid: str, filepath: str) -> str:
        """Encrypt a file with AES-256-GCM, upload via HTTP Upload, send aesgcm:// URL via OMEMO."""
        path = Path(filepath).expanduser().resolve()
        if not path.is_file():
            raise FileNotFoundError(f"File not found: {path}")

        content_type = mimetypes.guess_type(str(path))[0] or "application/octet-stream"
        plaintext = path.read_bytes()

        # Encrypt file with AES-256-GCM (XEP-0454)
        key = AESGCM.generate_key(bit_length=256)  # 32 bytes
        iv = os.urandom(12)                          # 12 bytes
        aesgcm = AESGCM(key)
        encrypted_blob = aesgcm.encrypt(iv, plaintext, None)  # ciphertext || 16-byte GCM tag

        log.info("Uploading encrypted file: %s (%s, %d -> %d bytes)",
                 path.name, content_type, len(plaintext), len(encrypted_blob))

        # Upload encrypted blob via HTTP File Upload (XEP-0363)
        url = await self["xep_0363"].upload_file(
            filename=path.name,
            size=len(encrypted_blob),
            content_type="application/octet-stream",
            input_file=io.BytesIO(encrypted_blob),
            timeout=60,
        )

        # Build aesgcm:// URL with key material in fragment
        parsed = urlparse(url)
        fragment = iv.hex() + key.hex()
        aesgcm_url = urlunparse(("aesgcm", parsed.netloc, parsed.path,
                                  parsed.params, parsed.query, fragment))

        log.info("File uploaded, aesgcm URL: %s", aesgcm_url)

        # Send the aesgcm:// URL inside an OMEMO-encrypted message
        await self.send_encrypted_or_plain(to_jid, aesgcm_url)

        return aesgcm_url

    async def on_message(self, msg):
        if msg["type"] not in ("chat", "normal"):
            return

        sender = msg["from"].bare

        # Try to decrypt OMEMO message
        xep_0384: XEP_0384 = self["xep_0384"]
        is_encrypted = xep_0384.is_encrypted(msg)
        body = None

        if is_encrypted:
            try:
                decrypted_msg, device_info = await xep_0384.decrypt_message(msg)
                body = decrypted_msg["body"]
                log.info("Decrypted OMEMO message from %s (device: %s)", sender, device_info)
            except Exception as e:
                log.error("OMEMO decryption failed: %s", e)
                await self.send_encrypted_or_plain(sender, f"Failed to decrypt your message: {e}")
                return
        else:
            body = msg["body"]

        if not body:
            return

        body = body.strip()
        log.info("Message from %s%s: %s", sender, " (OMEMO)" if is_encrypted else "", body[:100])

        if sender != ALLOWED_JID:
            await self.send_encrypted_or_plain(sender, "Sorry, I'm only configured to chat with my owner.")
            return

        # Handle special commands
        if body.lower() == "/reset":
            sessions.pop(sender, None)
            await self.send_encrypted_or_plain(sender, "Conversation reset. Starting fresh!")
            return

        if body.lower() == "/status":
            sid = sessions.get(sender, "none")
            encrypted_status = "OMEMO" if is_encrypted else "plaintext"
            await self.send_encrypted_or_plain(sender, f"Session: {sid}\nEncryption: {encrypted_status}")
            return

        if body.lower().startswith("/sendfile "):
            filepath = body[10:].strip()
            try:
                url = await self.send_file(sender, filepath)
                await self.send_encrypted_or_plain(sender, f"File sent: {Path(filepath).name}")
            except FileNotFoundError as e:
                await self.send_encrypted_or_plain(sender, str(e))
            except Exception as e:
                log.error("File upload failed: %s", e)
                await self.send_encrypted_or_plain(sender, f"File upload failed: {e}")
            return

        # Send composing state
        try:
            composing = self.make_message(mto=msg["from"], mtype="chat")
            composing.xml.append(
                slixmpp.ET.Element("{http://jabber.org/protocol/chatstates}composing")
            )
            composing.send()
        except Exception:
            pass

        session_id = sessions.get(sender)

        try:
            reply, new_session_id = await ask_claude(body, session_id)
            sessions[sender] = new_session_id

            # Check if Claude's response contains file send markers
            # Format: [SENDFILE:/path/to/file]
            file_markers = re.findall(r'\[SENDFILE:(.*?)\]', reply)
            if file_markers:
                # Remove markers from the text reply
                clean_reply = re.sub(r'\[SENDFILE:.*?\]\s*', '', reply).strip()
                if clean_reply:
                    await self.send_encrypted_or_plain(sender, clean_reply)
                # Send each file
                for fpath in file_markers:
                    fpath = fpath.strip()
                    try:
                        url = await self.send_file(sender, fpath)
                        log.info("Sent file via Claude request: %s", fpath)
                    except Exception as fe:
                        await self.send_encrypted_or_plain(sender, f"Failed to send file {fpath}: {fe}")
            else:
                # Split long messages
                max_len = 4000
                if len(reply) <= max_len:
                    await self.send_encrypted_or_plain(sender, reply)
                else:
                    for i in range(0, len(reply), max_len):
                        chunk = reply[i : i + max_len]
                        await self.send_encrypted_or_plain(sender, chunk)
                        await asyncio.sleep(0.5)
        except asyncio.TimeoutError:
            await self.send_encrypted_or_plain(
                sender, "Sorry, the response took too long (>120s). Try a simpler question."
            )
        except Exception as e:
            log.error("Error: %s", e)
            await self.send_encrypted_or_plain(sender, f"Error: {e}")


RECONNECT_DELAY_INITIAL = 5
RECONNECT_DELAY_MAX = 300


async def main():
    bot = ClaudeBot()
    bot.reconnect_delay = RECONNECT_DELAY_INITIAL

    while True:
        bot.connect(XMPP_SERVER, 5222)
        log.info("Connecting to %s ...", XMPP_SERVER)

        try:
            await bot.disconnected
        except Exception as e:
            log.error("Connection error: %s", e)

        delay = bot.reconnect_delay
        log.warning("Disconnected. Reconnecting in %d seconds ...", delay)
        await asyncio.sleep(delay)
        bot.reconnect_delay = min(delay * 2, RECONNECT_DELAY_MAX)


if __name__ == "__main__":
    asyncio.run(main())
