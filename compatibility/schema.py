"""Verify the public Rust schema without executing downloaded source."""
import hashlib
import json
import re
from pathlib import Path
from urllib.request import urlopen

FETCH_TIMEOUT = 20
MAX_SCHEMA_BYTES = 1_000_000

try:
    source = "https://raw.githubusercontent.com/xai-org/grok-build/main/crates/codegen/xai-grok-session-events/src/types.rs"
    with urlopen(source, timeout=FETCH_TIMEOUT) as response:
        schema = response.read(MAX_SCHEMA_BYTES)
    version = re.search(rb'EVENT_SCHEMA_VERSION:\s*&str\s*=\s*"([^"]+)"', schema).group(1).decode()
    fields = [b'TurnStarted', b'session_id', b'session_relationship', b'TurnEnded',
              b'PermissionRequested', b'PermissionResolved', b'snake_case']
    valid = version == "1.0" and all(field in schema for field in fields)
    data = {"schema": version, "sha256": hashlib.sha256(schema).hexdigest(), "valid": valid}
except Exception as exc:
    data = {"valid": False, "error": str(exc)}
Path("grok-schema.json").write_text(json.dumps(data))
