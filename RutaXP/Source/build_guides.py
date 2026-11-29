#!/usr/bin/env python3
"""Build the bundled Lua data from editable leveling.json; Python stdlib only.

From the addon workspace:
    python RutaXP/Source/build_guides.py

Edit leveling.json for route or translation corrections, then rebuild. The
snapshot preserves upstream goal fields, grouping, conditions and coordinate
frames. It does not require the upstream compiler or its private reference DB.
Numeric JSON object keys represent numeric Lua table keys (map/quest IDs).
Pinned navigation corrections in guide_overrides.json are reapplied by the
initial import tool, so a deliberate reimport preserves their source evidence.
"""

from __future__ import annotations

import argparse
import copy
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
from typing import Any


def lua_string(value: str) -> str:
    """Quote UTF-8 text for Lua 5.1, including literal control characters."""
    out = ['"']
    for char in value:
        code = ord(char)
        if char == "\\":
            out.append("\\\\")
        elif char == '"':
            out.append('\\"')
        elif char == "\n":
            out.append("\\n")
        elif char == "\r":
            out.append("\\r")
        elif char == "\t":
            out.append("\\t")
        elif code < 32 or code == 127:
            out.append(f"\\{code:03d}")
        else:
            out.append(char)
    out.append('"')
    return "".join(out)


def lua_key(key: Any) -> str:
    if isinstance(key, int) or (isinstance(key, str) and key.isdecimal()):
        return f"[{int(key)}]"
    # Always bracket string keys: 'until' and other Lua keywords stay valid.
    return f"[{lua_string(str(key))}]"


def lua_value(value: Any, indent: int = 0, compact: bool = False) -> str:
    if value is None:
        return "nil"
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, str):
        return lua_string(value)
    if isinstance(value, (int, float)):
        if isinstance(value, float) and not math.isfinite(value):
            raise ValueError("Lua data must not contain non-finite numbers")
        return repr(value)
    if not isinstance(value, (list, dict)):
        raise TypeError(f"Cannot emit {type(value).__name__} to Lua")
    if not value:
        return "{}"
    # Each goal occupies one line, keeping a large guide readable without
    # producing thousands of lines for its spawn clusters and candidates.
    if compact:
        if isinstance(value, list):
            parts = [lua_value(item, compact=True) for item in value]
        else:
            parts = [f"{lua_key(key)} = {lua_value(item, compact=True)}" for key, item in value.items()]
        return "{ " + ", ".join(parts) + " }"
    pad, child = "\t" * indent, "\t" * (indent + 1)
    if isinstance(value, list):
        lines = [child + lua_value(item, indent + 1, compact=isinstance(item, dict) and "t" in item) + "," for item in value]
    else:
        lines = [child + lua_key(key) + " = " + lua_value(item, indent + 1) + "," for key, item in value.items()]
    return "{\n" + "\n".join(lines) + "\n" + pad + "}"


def apply_guide_overrides(document: dict[str, Any], path: Path) -> list[str]:
    """Reapply audited navigation hints on import without changing quest logic.

    Individual corrections use a donor in the same step. Native contact points
    apply to visits to the recorded NPC or object on that map, across chapters.
    """
    if not path.is_file():
        return []
    payload = path.read_bytes()
    overlay = json.loads(payload)
    source = document["provenance"]
    if overlay.get("schemaVersion") != 1 or overlay.get("sourceCommit") != source["commit"]:
        raise ValueError("Guide corrections do not match the pinned source")
    applied = []
    allowed = {"npc", "npcName", "map", "x", "y", "z", "f"}
    for patch in overlay.get("overrides", []):
        guides = [g for g in document["guides"] if g["id"] == patch["guideID"]]
        if len(guides) != 1:
            raise ValueError(f"Correction guide must match exactly once: {patch['id']}")
        step_index = patch["step"]
        if not isinstance(step_index, int) or not 1 <= step_index <= len(guides[0]["steps"]):
            raise ValueError(f"Invalid correction step: {patch['id']}")
        goals = guides[0]["steps"][step_index - 1]["goals"]

        def match(selector: dict[str, Any]) -> dict[str, Any]:
            hits = [g for g in goals if all(g.get(k) == v for k, v in selector.items())]
            if len(hits) != 1:
                raise ValueError(f"Correction goal must match exactly once: {patch['id']}")
            return hits[0]

        goal, donor = match(patch["match"]), match(patch["copyFrom"])
        evidence = patch["provenance"]
        if source["inputSha256"].get(evidence["compiledFile"]) != evidence["compiledSha256"]:
            raise ValueError(f"Correction evidence does not match source: {patch['id']}")
        fields = patch["copyFields"]
        if not fields or any(key not in allowed or key not in donor for key in fields):
            raise ValueError(f"Invalid correction navigation fields: {patch['id']}")
        if set(patch.get("set", {})) - {"note"}:
            raise ValueError(f"Corrections cannot change quest semantics: {patch['id']}")
        goal.update({key: donor[key] for key in fields})
        goal.update(patch.get("set", {}))
        applied.append(patch["id"])
    for contact in overlay.get("nativeNpcLocations", []):
        if not contact.get("provenance") or not all(isinstance(contact.get(k), (int, float))
                and not isinstance(contact[k], bool) and 0 < contact[k] < 100 for k in ("x", "y")):
            raise ValueError("Invalid native contact coordinates: " + contact["id"])
        visits = [goal for guide in document["guides"] for step in guide["steps"] for goal in step["goals"]
                  if goal.get("npc") == contact["npc"] and goal.get("map") == contact["map"]
                  and goal.get("t") in ("accept", "turnin")]
        if not visits:
            raise ValueError("Native contact has no matching quest visit: " + contact["id"])
        for goal in visits:
            goal.update(x=contact["x"], y=contact["y"], f="l")
        applied.append(contact["id"])
    for contact in overlay.get("nativeObjectLocations", []):
        if not contact.get("provenance") or not all(isinstance(contact.get(k), (int, float))
                and not isinstance(contact[k], bool) and math.isfinite(contact[k]) and 0 < contact[k] < 100
                for k in ("x", "y")) or not all(isinstance(contact.get(k), int)
                and not isinstance(contact[k], bool) and contact[k] > 0 for k in ("item", "object", "map")):
            raise ValueError("Invalid native object coordinates: " + contact["id"])
        visits = [(guide, step, goal) for guide in document["guides"] for step in guide["steps"] for goal in step["goals"]
                  if goal.get("map") == contact["map"] and goal.get("t") == "collect"
                  and (goal.get("obj") == contact["object"] or goal.get("object") == contact["object"]
                       or goal.get("item") == contact["item"] and goal.get("fromKind") == "object")]
        if not visits:
            raise ValueError("Native object has no matching collection: " + contact["id"])
        for _, _, goal in visits:
            goal.update(x=contact["x"], y=contact["y"], f="l")
            if contact.get("note"):
                goal["note"] = contact["note"]
        for hint in contact.get("visitText", []):
            matches = [step for guide, step, _ in visits if guide["id"] == hint["guideID"]]
            if len(matches) != 1 or not hint.get("title") or not hint.get("note"):
                raise ValueError("Native object visit text must match exactly once: " + contact["id"])
            matches[0].update(title=hint["title"], note=hint["note"])
        applied.append(contact["id"])
    source["localOverrides"] = {
        "file": "Source/guide_overrides.json", "sha256": hashlib.sha256(payload).hexdigest(), "applied": applied,
    }
    fields = Counter(key for guide in document["guides"] for step in guide["steps"] for goal in step["goals"] for key in goal)
    document["statistics"]["goalFields"] = dict(sorted(fields.items()))
    return applied


ROUTE_FIELDS = ("t", "quest", "oi", "item", "count", "pre", "preAll", "closedBy", "chainStarted", "only", "optional",
                "optionalWhenOffered", "minLevel", "maxLevel", "level", "n", "class", "group", "order",
                "profLine", "profRank", "profName", "requiresSkill", "departure", "departureLand", "arrival", "arrivalDock",
                "stopover", "arrivalAlternatives", "visitQuest", "requiredTravel",
                "directTurninFor", "resultItem", "creditFromBags", "retryAfter")


def route_shape(guide: dict[str, Any]) -> str:
    """Fingerprint quest semantics, independently of translated text/navigation."""
    shape = [{"only": step.get("only"), "goals": [
        {key: goal[key] for key in ROUTE_FIELDS if key in goal} for goal in step["goals"]
    ]} for step in guide["steps"]]
    return hashlib.sha256(json.dumps(shape, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def reviewed_additions(revision: dict[str, Any]) -> dict[str, Any]:
    additions = revision.get("addedGoals", {})
    if not isinstance(additions, dict):
        raise ValueError("Invalid added goals: " + revision["id"])
    for key, value in additions.items():
        goal = value.get("goal", {}) if isinstance(value, dict) else {}
        quest_action = isinstance(goal.get("quest"), int) and not isinstance(goal.get("quest"), bool) \
            and goal["quest"] > 0 and goal.get("t") in {"accept", "turnin", "kill", "collect", "complete"}

        def point_valid(point):
            return isinstance(point, dict) and isinstance(point.get("map"), int) \
                and not isinstance(point["map"], bool) and point["map"] > 0 \
                and point.get("f") in {"e", "l"} \
                and all(isinstance(point.get(field), (int, float)) and not isinstance(point[field], bool)
                        and math.isfinite(point[field]) and 0 < point[field] < 100 for field in ("x", "y")) \
                and ("radius" not in point or isinstance(point["radius"], (int, float))
                     and not isinstance(point["radius"], bool) and math.isfinite(point["radius"]) and point["radius"] > 0)

        boat_action = goal.get("t") == "boat" and "quest" not in goal and "questID" not in goal \
            and isinstance(goal.get("location"), str) and bool(goal["location"].strip()) \
            and all(point_valid(goal.get(field)) for field in ("departure", "arrival", "arrivalDock"))
        if boat_action:
            boat_action = goal["departure"]["map"] != goal["arrival"]["map"] \
                and goal["arrivalDock"]["map"] == goal["arrival"]["map"] \
                and all(goal.get(field) == goal["departure"][field] for field in ("map", "x", "y", "f")) \
                and ("departureLand" not in goal or point_valid(goal["departureLand"]) \
                     and goal["departureLand"]["map"] == goal["departure"]["map"])
            if "stopover" in goal:
                stop = goal["stopover"]
                boat_action = boat_action and point_valid(stop) and isinstance(stop.get("name"), str) \
                    and bool(stop["name"].strip()) and stop["map"] not in (goal["departure"]["map"], goal["arrival"]["map"])
            if "arrivalAlternatives" in goal:
                alternatives = goal["arrivalAlternatives"]
                boat_action = boat_action and isinstance(alternatives, list) and bool(alternatives) \
                    and all(point_valid(p) and p["map"] == goal["arrival"]["map"] for p in alternatives)
            if "visitQuest" in goal:
                boat_action = boat_action and type(goal["visitQuest"]) is int and goal["visitQuest"] > 0
        if not isinstance(key, str) or not key or not (quest_action or boat_action) or not value.get("evidence"):
            raise ValueError("New quest action or boat needs explicit valid evidence: " + revision["id"])
    return additions


def reviewed_retirements(revision: dict[str, Any]) -> dict[str, Any]:
    retired = revision.get("retiredGoals", {})
    if not isinstance(retired, dict):
        raise ValueError("Invalid retired goals: " + revision["id"])
    for record in retired.values():
        if not isinstance(record, dict) or not record.get("evidence") or not isinstance(record.get("match"), dict) \
                or not record["match"].get("t"):
            raise ValueError("Retiring an action needs a source match and evidence: " + revision["id"])
    if retired and not revision.get("previousGoalCounts"):
        raise ValueError("Retiring an action needs a progress migration: " + revision["id"])
    return retired


def revision_progress(revision: dict[str, Any]) -> dict[str, Any] | None:
    """Derive character progress maps from the exact reviewed source references."""
    counts = revision.get("previousGoalCounts")
    if counts is None:  # Westfall revision 1 -> 2 retains its existing runtime migration.
        return None
    if not counts or any(not isinstance(count, int) or count < 1 for count in counts):
        raise ValueError("Invalid previous goal counts: " + revision["id"])
    entries = revision.get("steps")
    if revision.get("preserveSteps"):
        if entries is not None:
            raise ValueError("Revision cannot preserve and reorder steps together: " + revision["id"])
        entries = [{"sourceStep": index} for index in range(1, len(counts) + 1)]
    additions = reviewed_additions(revision)
    retired = reviewed_retirements(revision)
    mapping, steps, added_keys, used_additions = {}, {}, [], set()
    replacement_steps = {}
    for si, entry in enumerate(entries or [], 1):
        if "cursorFromStep" in entry:
            previous = entry["cursorFromStep"]
            if not isinstance(previous, int) or not 1 <= previous <= len(counts) or str(previous) in replacement_steps:
                raise ValueError("Invalid replacement step: " + revision["id"])
            replacement_steps[str(previous)] = si
        old_step = entry.get("sourceStep")
        if old_step is not None:
            if not 1 <= old_step <= len(counts):
                raise ValueError("Invalid migration source step: " + revision["id"])
            refs = [[old_step, gi] for gi in range(1, counts[old_step - 1] + 1)
                    if gi not in entry.get("omitGoals", [])]
        else:
            refs = entry["goals"]
        for gi, ref in enumerate(refs, 1):
            if isinstance(ref, dict):
                key = ref.get("added")
                if set(ref) != {"added"} or key not in additions or key in used_additions:
                    raise ValueError("Invalid added goal reference: " + revision["id"])
                used_additions.add(key)
                added_keys.append(f"{si}:{gi}")
                continue
            old_si, old_gi = ref
            key = f"{old_si}:{old_gi}"
            if key in mapping or not 1 <= old_si <= len(counts) or not 1 <= old_gi <= counts[old_si - 1]:
                raise ValueError("Invalid migration goal reference: " + revision["id"])
            mapping[key] = f"{si}:{gi}"
            steps[str(old_si)] = min(si, steps.get(str(old_si), si))
    expected = {f"{si}:{gi}" for si, count in enumerate(counts, 1) for gi in range(1, count + 1)}
    if set(mapping) & set(retired) or set(mapping) | set(retired) != expected or used_additions != set(additions):
        raise ValueError("Migration must retain every source goal: " + revision["id"])
    if steps.keys() & replacement_steps.keys() or len(steps) + len(replacement_steps) != len(counts):
        raise ValueError("Every replaced step needs exactly one cursor destination: " + revision["id"])
    steps.update(replacement_steps)
    if revision.get("preservePendingVisits"):
        # A saved cursor says nothing about completion of later visits. If a
        # future action moved earlier, resume early enough to consult the log.
        earliest = len(entries)
        for old in range(len(counts), 0, -1):
            earliest = min(earliest, steps[str(old)])
            steps[str(old)] = earliest
    changed = {old: new for old, new in mapping.items() if old != new}
    steps[str(len(counts) + 1)] = len(entries) + 1
    first = revision.get("firstAffectedStep", min((int(key.split(":")[0]) for key in changed), default=len(counts) + 1))
    if not isinstance(first, int) or not 1 <= first <= len(counts) + 1:
        raise ValueError("Invalid first affected step: " + revision["id"])
    result = {"from": revision["previousRevision"], "to": revision["revision"],
            "goalMap": changed, "stepMap": steps,
            "affectedQuestIDs": sorted(set(revision.get("affectedQuestIDs", []))),
            "previousStepCount": len(counts),
            "firstAffectedStep": first}
    if added_keys:
        result["addedGoalKeys"] = added_keys
    if retired:
        result["retiredGoalKeys"] = dict.fromkeys(retired, True)
    if revision.get("retiredRecoveryQuestIDs"):
        result["retiredRecoveryQuestIDs"] = revision["retiredRecoveryQuestIDs"]
    return result


def current_goal_key(guide: dict[str, Any], step: int, goal: int) -> tuple[int, int] | None:
    """Translate original navigation-evidence keys through reviewed route moves."""
    key = f"{step}:{goal}"
    for migration in guide.get("progressMigrations", []):
        if key in migration.get("retiredGoalKeys", {}):
            return None
        key = migration.get("goalMap", {}).get(key, key)
    return tuple(int(value) for value in key.split(":"))


def apply_guide_revisions(document: dict[str, Any], path: Path) -> list[str]:
    """Apply reviewed corrections and account for each original action.

    Each revision has exact before/after semantic fingerprints and explicit
    evidence. It is deliberately separate from the navigation-only overlays.
    """
    if not path.is_file():
        return []
    payload = path.read_bytes()
    overlay = json.loads(payload)
    if overlay.get("schemaVersion") != 1 or overlay.get("sourceCommit") != document["provenance"]["commit"]:
        raise ValueError("Guide revisions do not match the pinned source")
    applied = []
    by_guide_revision = {}
    for entry in overlay.get("revisions", []):
        key = (entry["guideID"], entry["revision"])
        if key in by_guide_revision:
            raise ValueError("Duplicate guide revision: " + entry["id"])
        by_guide_revision[key] = entry
    for revision in overlay.get("revisions", []):
        matches = [guide for guide in document["guides"] if guide["id"] == revision["guideID"]]
        if len(matches) != 1 or not revision.get("evidence"):
            raise ValueError("Revision needs one guide and evidence: " + revision["id"])
        guide = matches[0]
        current_revision = guide.get("routeRevision", 1)
        if current_revision > revision["revision"]:
            # A rebuilt snapshot may already include several reviewed changes.
            # Only a known, fingerprint-checked successor can supersede one.
            current = by_guide_revision.get((guide["id"], current_revision))
            if not current or route_shape(guide) != current["resultShape"]:
                raise ValueError("Revised guide semantics changed: " + revision["id"])
            ancestor = current
            while ancestor["revision"] > revision["revision"]:
                ancestor = by_guide_revision.get((guide["id"], ancestor["previousRevision"]))
                if not ancestor:
                    raise ValueError("Missing guide revision ancestor: " + revision["id"])
            if ancestor["id"] != revision["id"]:
                raise ValueError("Guide revision is not an ancestor: " + revision["id"])
            applied.append(revision["id"])
            continue
        if guide.get("routeRevision", 1) == revision["revision"]:
            if route_shape(guide) != revision["resultShape"]:
                raise ValueError("Revised guide semantics changed: " + revision["id"])
            applied.append(revision["id"])
            continue
        if guide.get("routeRevision", 1) != revision["previousRevision"] or route_shape(guide) != revision["sourceShape"]:
            raise ValueError("Revision source semantics changed: " + revision["id"])
        original = guide["steps"]
        if revision.get("previousGoalCounts") is not None and revision["previousGoalCounts"] != [len(s["goals"]) for s in original]:
            raise ValueError("Migration source goal counts changed: " + revision["id"])
        additions = reviewed_additions(revision)
        retired = reviewed_retirements(revision)
        revised, used, used_additions = [], [], set()
        entries = revision.get("steps")
        if revision.get("preserveSteps"):
            if entries is not None:
                raise ValueError("Revision cannot preserve and reorder steps together: " + revision["id"])
            entries = [{"sourceStep": index} for index in range(1, len(original) + 1)]
        for entry in entries or []:
            if "sourceStep" in entry:
                source_index = entry["sourceStep"]
                step = copy.deepcopy(original[source_index - 1])
                refs = [[source_index, index] for index in range(1, len(step["goals"]) + 1)
                        if index not in entry.get("omitGoals", [])]
                step.update(copy.deepcopy(entry.get("set", {})))
            else:
                refs = entry["goals"]
                step = {key: copy.deepcopy(value) for key, value in entry.items() if key not in ("goals", "cursorFromStep")}
            step["goals"] = []
            for ref in refs:
                if isinstance(ref, dict):
                    key = ref.get("added")
                    if set(ref) != {"added"} or key not in additions or key in used_additions:
                        raise ValueError("Invalid added goal reference: " + revision["id"])
                    used_additions.add(key)
                    step["goals"].append(copy.deepcopy(additions[key]["goal"]))
                else:
                    si, gi = ref
                    step["goals"].append(copy.deepcopy(original[si - 1]["goals"][gi - 1]))
                    used.append((si, gi))
            if not step["goals"]:
                raise ValueError("Revision produces an empty step: " + revision["id"])
            revised.append(step)
        expected = [(si, gi) for si, step in enumerate(original, 1) for gi in range(1, len(step["goals"]) + 1)]
        for si, gi in expected:
            record = retired.get(f"{si}:{gi}")
            if record:
                goal = original[si - 1]["goals"][gi - 1]
                if any(goal.get(k) != v for k, v in record["match"].items()):
                    raise ValueError("Retired source action changed: " + revision["id"])
                used.append((si, gi))
        if sorted(used) != expected or used_additions != set(additions):
            raise ValueError("Revision must retain every goal exactly once: " + revision["id"])
        for patch in revision.get("goalChanges", []):
            goals = [goal for step in revised for goal in step["goals"]
                     if all(goal.get(key) == value for key, value in patch["match"].items())]
            if len(goals) != patch["count"]:
                raise ValueError("Revision goal selector changed: " + revision["id"])
            for goal in goals:
                for key in patch.get("unset", []):
                    # Changing a contact into an inventory objective or a note
                    # also retires its NPC, position and old quest-level label.
                    contact_fields = ("npc", "npcName", "map", "x", "y", "z", "f", "qlvl")
                    if (key not in ROUTE_FIELDS and key not in contact_fields) or key not in goal:
                        raise ValueError("Revision cannot remove an unexpected field: " + revision["id"])
                    del goal[key]
                goal.update(copy.deepcopy(patch["set"]))
        for step in revised:
            for key in ("title", "note", "text"):
                if isinstance(step.get(key), str):
                    for old, new in revision.get("textReplacements", {}).items():
                        step[key] = step[key].replace(old, new)
            for goal in step["goals"]:
                for key in ("npcName", "note", "text"):
                    if isinstance(goal.get(key), str):
                        for old, new in revision.get("textReplacements", {}).items():
                            goal[key] = goal[key].replace(old, new)
        candidate = dict(guide, steps=revised)
        if route_shape(candidate) != revision["resultShape"]:
            raise ValueError("Revision result does not match reviewed semantics: " + revision["id"])
        guide["steps"], guide["routeRevision"] = revised, revision["revision"]
        applied.append(revision["id"])
    for guide in document["guides"]:
        migrations = [revision_progress(revision) for revision in overlay.get("revisions", [])
                      if revision["guideID"] == guide["id"] and revision["revision"] <= guide.get("routeRevision", 1)]
        migrations = [entry for entry in migrations if entry is not None]
        if migrations:
            guide["progressMigrations"] = migrations
    document["provenance"]["routeRevisions"] = {
        "file": "Source/guide_revisions.json", "sha256": hashlib.sha256(payload).hexdigest(), "applied": applied,
    }
    document["statistics"]["steps"] = sum(len(guide["steps"]) for guide in document["guides"])
    goal_types = Counter(goal["t"] for guide in document["guides"] for step in guide["steps"] for goal in step["goals"])
    document["statistics"]["goals"] = sum(goal_types.values())
    document["statistics"]["goalTypes"] = dict(sorted(goal_types.items()))
    return applied


def apply_guide_locations(document: dict[str, Any], path: Path) -> list[str]:
    """Apply pinned, additive navigation evidence without changing quest logic."""
    if not path.is_file():
        return []
    payload = path.read_bytes()
    overlay = json.loads(payload)
    provenance = document["provenance"]
    if overlay.get("schemaVersion") != 1 or overlay.get("sourceCommit") != provenance["commit"]:
        raise ValueError("Guide locations do not match the pinned source")
    compiled = "addon/SendaFH_Guides/Guides.lua"
    if overlay.get("sourceFiles", {}).get(compiled) != provenance["inputSha256"].get(compiled):
        raise ValueError("Guide locations do not match the compiled guides")
    guides = {guide["id"]: guide for guide in document["guides"]}
    applied, seen = [], set()
    for patch in overlay.get("patches", []):
        identity = patch["id"]
        if identity in seen:
            raise ValueError("Duplicate location correction: " + identity)
        seen.add(identity)
        guide = guides.get(patch["guideID"])
        si, gi = patch["step"], patch["goal"]
        if guide:
            destination = current_goal_key(guide, si, gi)
            if destination is None:
                continue
            si, gi = destination
        if not guide or not isinstance(si, int) or not 1 <= si <= len(guide["steps"]):
            raise ValueError("Invalid location guide/step: " + identity)
        goals = guide["steps"][si - 1]["goals"]
        if not isinstance(gi, int) or not 1 <= gi <= len(goals):
            raise ValueError("Invalid location goal: " + identity)
        goal = goals[gi - 1]
        if not patch.get("match") or any(goal.get(key) != value for key, value in patch["match"].items()):
            raise ValueError("Location correction target changed: " + identity)
        fields = patch["set"]
        if not fields or set(fields) - {"candidates", "navigationHint", "navigationMode"}:
            raise ValueError("Locations cannot change quest semantics: " + identity)
        if "navigationMode" in fields and fields["navigationMode"] not in ("inventory", "ability", "escort"):
            raise ValueError("Invalid action navigation mode: " + identity)
        for candidate in fields.get("candidates", []):
            if not isinstance(candidate, dict) or not all(isinstance(candidate.get(key), (int, float))
                    and not isinstance(candidate[key], bool) and math.isfinite(candidate[key]) for key in ("map", "x", "y")):
                raise ValueError("Invalid location coordinates: " + identity)
            if candidate["map"] <= 0 or candidate["map"] != int(candidate["map"]) or not all(0 <= candidate[key] <= 100 for key in ("x", "y")):
                raise ValueError("Location coordinates out of bounds: " + identity)
            if candidate.get("f") not in ("e", "l"):
                raise ValueError("Location requires an explicit coordinate frame: " + identity)
        if not patch.get("evidence"):
            raise ValueError("Location correction needs evidence: " + identity)
        for key, value in fields.items():
            if key in goal and goal[key] != value:
                raise ValueError("Location correction would replace authored data: " + identity)
            goal[key] = value
        applied.append(identity)
    provenance["navigationCoverage"] = {
        "file": "Source/guide_locations.json", "sha256": hashlib.sha256(payload).hexdigest(),
        "sourceFiles": overlay["sourceFiles"], "applied": applied,
    }
    fields = Counter(key for guide in document["guides"] for step in guide["steps"] for goal in step["goals"] for key in goal)
    document["statistics"]["goalFields"] = dict(sorted(fields.items()))
    return applied


def build(snapshot_path: Path, addon_path: Path) -> dict[str, int]:
    document = json.loads(snapshot_path.read_text(encoding="utf-8"))
    if document.get("schemaVersion") != 1:
        raise ValueError("Unsupported leveling snapshot schema")
    guides = document["guides"]
    if not isinstance(guides, list) or not guides:
        raise ValueError("The snapshot must contain a non-empty guides array")
    ids = [guide["id"] for guide in guides]
    if len(ids) != len(set(ids)):
        raise ValueError("Duplicate guide ID")
    for guide in guides:
        if not guide.get("steps") or guide.get("category") != "Leveling":
            raise ValueError(f"Invalid leveling guide: {guide.get('id')}")
        for step in guide["steps"]:
            if not isinstance(step.get("goals"), list) or not step["goals"]:
                raise ValueError(f"A step has no goals: {guide['id']}")

    addon_path.mkdir(parents=True, exist_ok=True)
    source = document["provenance"]
    header = (
        "-- Generated from Source/leveling.json by Source/build_guides.py.\n"
        "-- Edit the JSON snapshot and rebuild; preserve all goal semantics.\n"
        "-- Adapted from Polestar / SendaFH under GPL-3.0-only.\n"
        f"-- Source commit: {source['commit']}\n"
        "-- Copyright and data notices: Licenses/.\n"
        "local _, ns = ...\n\n"
    )
    output = [header]
    ordered_guides = sorted(
        guides,
        key=lambda g: (
            g.get("faction", ""),
            g.get("minLevel", 0),
            g.get("maxLevel", 0),
            0 if g.get("races") else 1,
            g["id"],
        ),
    )
    for guide in ordered_guides:
        # Separate functions preserve Lua 5.1's per-function constant budget.
        output.append(f"-- {guide['id']}\ndo\n\tlocal function register()\n\t\tns:RegisterGuide(")
        output.append(lua_value(guide, 2))
        output.append(")\n\tend\n\tregister()\nend\n\n")
    (addon_path / "Leveling.lua").write_text("".join(output), encoding="utf-8", newline="\n")
    frames = header + "-- Era coordinate frames. A goal's f='e' must be converted at runtime.\n"
    frames += "ns.mapFrames = " + lua_value(document["mapFrames"]) + "\n"
    (addon_path / "MapFrames.lua").write_text(frames, encoding="utf-8", newline="\n")
    return {
        "guides": len(guides),
        "steps": sum(len(guide["steps"]) for guide in guides),
        "goals": sum(len(step["goals"]) for guide in guides for step in guide["steps"]),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--input", type=Path, default=Path(__file__).with_name("leveling.json"))
    parser.add_argument("--output", type=Path, default=Path(__file__).resolve().parents[1])
    args = parser.parse_args()
    print(json.dumps(build(args.input, args.output), ensure_ascii=False, sort_keys=True))


if __name__ == "__main__":
    main()
