import json
import re
import shutil
import sys
from pathlib import Path


attachments, screenshots = map(Path, sys.argv[1:3])
manifest = attachments / "manifest.json"
if manifest.is_file():
    for test in json.loads(manifest.read_text(encoding="utf-8")):
        for attachment in test["attachments"]:
            match = re.match(
                r"0[1-6]-(Companions|Chats|Create|Visual-style|Live|Me)",
                attachment.get("suggestedHumanReadableName", ""),
            )
            source = attachments / attachment["exportedFileName"]
            if match and source.suffix.lower() == ".png":
                shutil.copyfile(source, screenshots / f"{match[0]}.png")
