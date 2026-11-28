"""Update a local WoW Forever price addon from Umbral Market's public hourly feed."""

import argparse
from concurrent.futures import ThreadPoolExecutor, as_completed
from contextlib import contextmanager
from dataclasses import dataclass, field
import gzip
from http.client import HTTPException
import json
import os
from pathlib import Path
import re
import stat
import tempfile
import time
from urllib.parse import urlencode
from urllib.request import Request, urlopen


REGIONS = ("eu", "us")
RULESETS = ("normal", "pvp", "rp", "rppvp")
FACTIONS = ("alliance", "horde", "neutral")
ADDON = "RutaXPMarketData"
SOURCE = "https://umbralmarket.com/api/forever/v1/"
CREDIT = "Data by Umbral Market: https://umbralmarket.com/forever"
HEADER = "-- RutaXP market data v1 "
HOUR = 3600
RETRY = 300
MAX_BYTES = 20 * 1024 * 1024
MAX_EXACT_INT = 2**53 - 1

# Short numeric strings keep other characters' markets cheap to load. Only the
# requested house's prices, and the requested item's variants, become Lua tables.
BOOTSTRAP = """local _, api = ...
RutaXPMarketData = RutaXPMarketData or {}

local function decodePrices(rows, numericKeys)
    local prices = {}
    for key, price in rows:gmatch("(%d[%d,]*)=(%d+)") do
        prices[numericKeys and tonumber(key) or key] = tonumber(price)
    end
    return prices
end

local function decodeVariants(rows)
    local byItem = {}
    for itemID, offers in rows:gmatch("(%d+):([^%s]+)") do
        byItem[tonumber(itemID)] = offers
    end
    return setmetatable({}, {__index = function(variants, itemID)
        if not byItem[itemID] then return end
        local offers = decodePrices(byItem[itemID], false)
        byItem[itemID] = nil
        rawset(variants, itemID, offers)
        return offers
    end})
end

function api.book(ts, plainRows, variantRows)
    return setmetatable({ts = ts}, {__index = function(book, key)
        local value
        if key == "prices" then
            value = decodePrices(plainRows, true)
            plainRows = nil
        elseif key == "variants" then
            value = decodeVariants(variantRows)
            variantRows = nil
        else
            return
        end
        rawset(book, key, value)
        return value
    end})
end
"""


@dataclass
class MarketSyncResult:
    updated: int = 0
    cached: int = 0
    errors: dict = field(default_factory=dict)
    busy: bool = False


def _fetch(endpoint, params):
    request = Request(SOURCE + endpoint + "?" + urlencode(params), headers={
        "Accept": "application/json", "Accept-Encoding": "gzip", "User-Agent": "RutaXP-Market/1",
    })
    with urlopen(request, timeout=12) as response:
        if response.headers.get("Content-Encoding", "").lower() == "gzip":
            with gzip.GzipFile(fileobj=response) as stream:
                data = stream.read(MAX_BYTES + 1)
        else:
            data = response.read(MAX_BYTES + 1)
    if len(data) > MAX_BYTES:
        raise ValueError("La respuesta de precios supera el tamaño admitido")
    return json.loads(data)


def _check_entry(path, directory=False):
    try:
        info = path.lstat()
    except FileNotFoundError:
        return
    if (stat.S_ISLNK(info.st_mode)
            or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT
            or (not directory and info.st_nlink > 1)):
        raise OSError(f"La ruta de precios contiene un enlace: {path}")
    expected = stat.S_ISDIR if directory else stat.S_ISREG
    if not expected(info.st_mode):
        raise OSError(f"Tipo de archivo inesperado en la ruta de precios: {path}")


def _atomic_write(path, data):
    _check_entry(path.parent, directory=True)
    _check_entry(path)
    temp = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    try:
        with temp:
            temp.write(data)
        os.replace(temp.name, path)
    finally:
        Path(temp.name).unlink(missing_ok=True)


@contextmanager
def _update_lock(folder):
    # The OS releases the lock on exit, including interrupted scheduled updates.
    lock_path = folder / ".sync.lock"
    _check_entry(lock_path)
    with lock_path.open("a+b") as lock:
        if os.name == "nt":
            import msvcrt
            if lock.seek(0, os.SEEK_END) == 0:
                lock.write(b"0")
                lock.flush()
            lock.seek(0)
            try:
                msvcrt.locking(lock.fileno(), msvcrt.LK_NBLCK, 1)
            except OSError:
                yield False
                return
        else:
            import fcntl
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                yield False
                return
        yield True


def _filename(scope):
    return scope.replace(":", "-") + ".lua"


def _prepare_addon(folder):
    # Stable file list lets /reload pick up a newly synced region or faction.
    files = [_filename(f"{r}:{s}:{f}") for r in REGIONS for s in RULESETS for f in FACTIONS]
    for filename in (*files, ADDON + ".toc", "Bootstrap.lua", ".checks.json"):
        _check_entry(folder / filename)
    toc = "\n".join((
        "## Interface: 16001", "## Title: RutaXP · Precios de mercado", f"## Notes: {CREDIT}",
        "## Version: 1", "", "Bootstrap.lua", *files, "",
    ))
    for filename, contents in ((ADDON + ".toc", toc), ("Bootstrap.lua", BOOTSTRAP)):
        path = folder / filename
        data = contents.encode("utf-8")
        if not path.is_file() or path.read_bytes() != data:
            _atomic_write(path, data)
    for filename in files:
        path = folder / filename
        if not path.exists():
            _atomic_write(path, b"-- No local snapshot yet.\n")


def _client_regions(addons_dir):
    config = addons_dir.parent.parent / "WTF" / "Config.wtf"
    try:
        contents = config.read_text(encoding="utf-8-sig", errors="replace")
    except FileNotFoundError:
        return REGIONS
    portal = re.search(r'(?im)^\s*SET\s+portal\s+"(eu|us)"\s*$', contents)
    return (portal[1].lower(),) if portal else REGIONS


def _choices(values, allowed):
    if isinstance(values, str):
        values = (values,)
    selected = tuple(dict.fromkeys(values))
    if not selected or not all(v in allowed for v in selected):
        raise ValueError(f"Selección de mercado no reconocida: {selected}")
    return selected


def _valid_int(n):
    return type(n) is int and 0 < n <= MAX_EXACT_INT


def _local_timestamp(path):
    with path.open("rb") as source:
        header = source.readline(80).decode("ascii", errors="ignore").strip()
    if header.startswith(HEADER) and header[len(HEADER):].isdigit():
        return int(header[len(HEADER):])
    return 0


def _catalog(data, region):
    if not isinstance(data, dict) or data.get("region") != region or not isinstance(data.get("sets"), list):
        raise ValueError("Respuesta de casas de subastas no válida")
    return {s["ruleset"]: s for s in data["sets"] if isinstance(s, dict)
            and s.get("ruleset") in RULESETS and not s.get("empty")}


def _download_book(scope, metadata, previous, now, fetch):
    region, _, faction = scope.split(":")
    params = {"region": region, "set": metadata["set"], "faction": faction}
    data = fetch("items", params)
    if (not isinstance(data, dict) or any(data.get(k) != v for k, v in params.items())
            or data.get("house") != metadata["houses"][faction]):
        raise ValueError("Los datos recibidos pertenecen a otro mercado")
    ts = data.get("ts")
    if not _valid_int(ts) or ts > now + 300 or ts < previous:
        raise ValueError("El proveedor devolvió una fecha no válida o anterior a la copia local")
    fields = data.get("fields")
    if not isinstance(fields, list) or not isinstance(data.get("rows"), list):
        raise ValueError("Formato de precios desconocido")
    positions = [fields.index(name) for name in ("id", "bkey", "mkt", "qty")]
    last = max(positions)
    plain, variants = {}, {}
    for row in data["rows"]:
        if not isinstance(row, list) or len(row) <= last:
            raise ValueError("Fila incompleta en la respuesta de precios")
        item, key, price, quantity = (row[p] for p in positions)
        if not _valid_int(item) or not isinstance(key, str):
            raise ValueError("Artículo o variante no válidos")
        if not _valid_int(price) or not _valid_int(quantity):
            continue
        if key == "":
            plain[item] = price
        elif re.fullmatch(r"[0-9]+(?:,[0-9]+)*", key):
            variants.setdefault(item, {})[key] = price
    if not plain and not variants:
        raise ValueError("La casa no ha devuelto ninguna cotización utilizable")
    base_rows = " ".join(f"{item}={price}" for item, price in sorted(plain.items()))
    variant_rows = "\n".join(f"{item}:" + ";".join(f"{key}={price}" for key, price in sorted(offers.items()))
                             for item, offers in sorted(variants.items()))
    body = (f'{HEADER}{ts}\nlocal _, api = ...\nRutaXPMarketData["{scope}"] = api.book({ts},\n'
            f'[[{base_rows}]],\n[[{variant_rows}]])\n')
    return ts, body.encode("ascii")


def sync_market_prices(addons_dir, regions=None, rulesets=RULESETS, factions=("alliance", "horde"),
                       *, fetch=None, now=None):
    """Refresh selected houses, retaining their last valid files after any provider error."""
    addons_dir = Path(addons_dir).absolute()
    if ".." in addons_dir.parts:
        raise OSError("La carpeta de precios contiene un componente '..'.")
    folder = addons_dir / ADDON
    for path in (*reversed(folder.parents), folder):
        _check_entry(path, directory=True)
    regions = _choices(_client_regions(addons_dir) if regions is None else regions, REGIONS)
    rulesets = _choices(rulesets, RULESETS)
    factions = _choices(factions, FACTIONS)
    fetch = _fetch if fetch is None else fetch
    now = int(time.time() if now is None else now)
    folder.mkdir(parents=True, exist_ok=True)
    result = MarketSyncResult()
    with _update_lock(folder) as acquired:
        if not acquired:
            result.busy = True
            return result
        _prepare_addon(folder)
        state_path = folder / ".checks.json"
        try:
            state = json.loads(state_path.read_bytes())
        except (FileNotFoundError, ValueError):
            state = {}
        if not isinstance(state, dict):
            state = {}
        before = dict(state)
        jobs = {}
        for region in regions:
            pending = {}
            for ruleset in rulesets:
                for faction in factions:
                    scope = f"{region}:{ruleset}:{faction}"
                    previous = _local_timestamp(folder / _filename(scope))
                    check = state.get(scope, {})
                    if isinstance(check, dict) and _valid_int(check.get("at")) and 0 <= now - check["at"] < HOUR:
                        if check.get("error") and now - check["at"] < RETRY:
                            result.errors[scope] = check["error"]
                            continue
                        if not check.get("error") and previous:
                            result.cached += 1
                            continue
                    pending[scope] = previous
            if not pending:
                continue
            try:
                catalog = _catalog(fetch("houses", {"region": region}), region)
            except (ValueError, OSError, HTTPException, EOFError) as exc:
                for scope in pending:
                    result.errors[scope] = str(exc)
                continue
            for scope, previous in pending.items():
                _, ruleset, faction = scope.split(":")
                metadata = catalog.get(ruleset, {})
                if (not isinstance(metadata.get("houses"), dict) or not _valid_int(metadata["houses"].get(faction))
                        or metadata.get("set") not in ("A", "B", "C", "D", "E")):
                    result.errors[scope] = "Casa no disponible en el catálogo de Umbral Market"
                elif previous and previous == metadata.get("updated"):
                    result.cached += 1
                    state[scope] = {"at": now}
                else:
                    jobs[scope] = (metadata, previous)

        with ThreadPoolExecutor(max_workers=3) as pool:
            tasks = {pool.submit(_download_book, scope, metadata, previous, now, fetch): scope
                     for scope, (metadata, previous) in jobs.items()}
            for task in as_completed(tasks):
                scope = tasks[task]
                try:
                    ts, content = task.result()
                    if ts == jobs[scope][1]:
                        result.cached += 1
                    else:
                        _atomic_write(folder / _filename(scope), content)
                        result.updated += 1
                    state[scope] = {"at": now}
                except (ValueError, OSError, HTTPException, EOFError) as exc:
                    result.errors[scope] = str(exc)
        for scope, error in result.errors.items():
            # A retry during a failure cooldown must not push its deadline forward.
            last = state.get(scope, {})
            if not (isinstance(last, dict) and last.get("error") == error and _valid_int(last.get("at"))
                    and 0 <= now - last["at"] < RETRY):
                state[scope] = {"at": now, "error": error}
        if state != before:
            _atomic_write(state_path, json.dumps(state, sort_keys=True).encode("utf-8"))
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--addons-dir", required=True, type=Path, help="Carpeta Interface/AddOns del cliente")
    parser.add_argument("--region", action="append", choices=REGIONS, help="Por defecto se lee el portal del cliente")
    parser.add_argument("--ruleset", action="append", choices=RULESETS)
    parser.add_argument("--faction", action="append", choices=FACTIONS)
    args = parser.parse_args()
    result = sync_market_prices(args.addons_dir, args.region, args.ruleset or RULESETS,
                                args.faction or ("alliance", "horde"))
    if result.busy:
        print("Ya hay una actualización de precios en curso.")
        return 0
    print(f"Mercados actualizados: {result.updated}. En caché: {result.cached}.")
    for market, error in sorted(result.errors.items()):
        print(f"{market}: {error}")
    return int(bool(result.errors))


if __name__ == "__main__":
    raise SystemExit(main())
