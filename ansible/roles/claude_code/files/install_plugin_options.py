#!/usr/bin/env python3
"""Adds the Claude Code plugin options that settings.json lacks.

PLUGIN_OPTIONS holds {"<plugin>@<marketplace>": {"<option>": value}}. A value
already in settings.json is kept, and every option that differs from
PLUGIN_OPTIONS is printed, one per line.

--save copies pluginConfigs aside before a marketplace removal deletes them.
The next run without it puts them back, ahead of the role's values. The rest
of the file is never printed, because it can hold credentials.

Exit codes: 0 = settings.json changed, 10 = nothing to add (or no
settings.json yet), anything else = failure.
"""
import json
import os
import shutil
import sys
import tempfile


def fill(target, source):
    """Copies what target lacks from source, at any depth; returns True if it did."""
    added = False
    for key, value in source.items():
        if isinstance(value, dict):
            added = fill(target.setdefault(key, {}), value) or added
        elif key not in target:
            target[key] = value
            added = True
    return added


def read_json(path):
    if not os.path.exists(path):
        return {}
    with open(path, encoding="utf-8") as f:
        return json.load(f)


def write_json(path, data, mode_from=None):
    """Replaces path atomically; mode 0600 unless mode_from gives another."""
    fd, staged = tempfile.mkstemp(dir=os.path.dirname(path))
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    if mode_from:
        shutil.copymode(mode_from, staged)
    os.replace(staged, path)


def save(path, saved_path):
    configs = read_json(path).get("pluginConfigs", {})
    # Left over from a run that failed after the removal: keep what it holds.
    fill(configs, read_json(saved_path).get("pluginConfigs", {}))
    if configs:
        write_json(saved_path, {"pluginConfigs": configs})
    return 0


def merge(settings, wanted):
    """Fills in the missing options and returns (added_any, differences)."""
    added = False
    differences = []
    for plugin, options in sorted(wanted.items()):
        config = settings.setdefault("pluginConfigs", {}).setdefault(plugin, {})
        current = config.setdefault("options", {})
        for name in sorted(current.keys() | options.keys()):
            if name not in current:
                current[name] = options[name]
                added = True
            elif name not in options:
                differences.append(f"{plugin} {name}: this machine {json.dumps(current[name])}, role unset")
            elif current[name] != options[name]:
                differences.append(
                    f"{plugin} {name}: this machine {json.dumps(current[name])}, role {json.dumps(options[name])}"
                )
    return added, differences


def main():
    claude_dir = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
    path = os.path.join(claude_dir, "settings.json")
    saved_path = os.path.join(claude_dir, "plugin-options.saved.json")
    if sys.argv[1:] == ["--save"]:
        return save(path, saved_path)
    if not os.path.exists(path):
        return 10
    settings = read_json(path)

    saved = read_json(saved_path).get("pluginConfigs", {})
    restored = bool(saved) and fill(settings.setdefault("pluginConfigs", {}), saved)
    added, differences = merge(settings, json.loads(os.environ["PLUGIN_OPTIONS"]))
    for line in differences:
        print(line)

    if added or restored:
        # Rename over the file a symlinked settings.json points to, so the
        # symlink stays. The backup keeps the old mode, as the new file does.
        target = os.path.realpath(path)
        if os.path.exists(path + ".bak"):
            os.remove(path + ".bak")
        shutil.copy2(path, path + ".bak")
        write_json(target, settings, mode_from=target)
    if os.path.exists(saved_path):
        os.remove(saved_path)
    return 0 if added or restored else 10


if __name__ == "__main__":
    sys.exit(main())
