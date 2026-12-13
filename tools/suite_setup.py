"""Portable installer entry point. With no arguments it opens the Windows setup."""
import argparse
from contextlib import ExitStack
import hashlib
import json
import os
from pathlib import Path
from queue import Empty, Queue
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import threading

# Support both a direct tools/ script and imports from the source checkout.
if __package__:
    sys.path.insert(0, str(Path(__file__).resolve().parent))
import build_personal_suite as composer
import official_sources
import market_prices
import release_deltas
from zipfile import ZipFile


LOCAL_COMPOSE_MODULES = ("OpenMap", "ForeverDungeonJournal")
INSTALL_VERSIONS = {"OpenMap": "v0.8.11", "ForeverDungeonJournal": "2.1.2", "Journey": "4.00.13"}
FOREVER_FLAVORS = ("_forever_", "_classic_beta_")
WOW_EXECUTABLES = ("Wow.exe", "WowB.exe", "WowT.exe", "WowClassic.exe", "WowClassicB.exe", "WowClassicT.exe", "WowForever.exe")


def resources():
    if getattr(sys, "frozen", False):
        return Path(sys._MEIPASS)
    return Path(__file__).resolve().parents[1]


def settings_root():
    return Path(os.environ.get("LOCALAPPDATA", Path.home())) / "RutaXP"


def forever_executable(exe):
    """Identify a renamed installation by its Windows file version (1.60.x)."""
    if os.name != "nt":
        return False
    import ctypes
    from ctypes import wintypes
    version = ctypes.windll.version
    size = version.GetFileVersionInfoSizeW(str(exe), None)
    if not size:
        return False
    data = ctypes.create_string_buffer(size)
    length = wintypes.UINT()
    translations = ctypes.POINTER(wintypes.WORD)()
    if not (version.GetFileVersionInfoW(str(exe), 0, size, data) and version.VerQueryValueW(
            data, r"\VarFileInfo\Translation", ctypes.byref(translations), ctypes.byref(length))):
        return False
    # WoW's fixed numeric version differs from its displayed FileVersion.
    for index in range(0, length.value // 2 - 1, 2):
        lang, codepage = translations[index:index + 2]
        key = rf"\StringFileInfo\{lang:04x}{codepage:04x}\FileVersion"
        value = ctypes.c_wchar_p()
        if version.VerQueryValueW(data, key, ctypes.byref(value), ctypes.byref(length)):
            if value.value and value.value.startswith("1.60."):
                return True
    return False


def valid_client(path):
    if not path.is_dir():
        return False
    executables = (path / name for name in WOW_EXECUTABLES)
    flavor = path.name.casefold()
    if flavor in FOREVER_FLAVORS:
        return (path / "Interface/AddOns").is_dir() or any(exe.is_file() for exe in executables)
    if flavor.startswith("_") and flavor.endswith("_"):
        return False
    return any(exe.is_file() and forever_executable(exe) for exe in executables)


def client_from(path):
    path = Path(path).expanduser().resolve()
    if path.name.casefold() == "addons" and path.parent.name.casefold() == "interface":
        path = path.parent.parent
    elif path.name.casefold() == "interface":
        path = path.parent
    if valid_client(path):
        return path
    clients = [path / flavor for flavor in FOREVER_FLAVORS if valid_client(path / flavor)]
    if len(clients) == 1:
        return clients[0]
    if clients:
        raise ValueError(f"Hay dos clientes de WoW Forever en {path}. Elige la carpeta del cliente con el que juegas.")
    raise ValueError(f"No se encuentra WoW Forever en {path}. En Battle.net, junto a Jugar, usa Mostrar en el "
                     "Explorador. En RutaXP selecciona la carpeta _forever_ o _classic_beta_ de esa instalación.")


def detect_client():
    saved = settings_root() / "client.txt"
    if saved.is_file():
        try:
            return client_from(saved.read_text(encoding="utf-8-sig").strip())
        except (OSError, UnicodeError, ValueError):
            pass
    return None


def game_root(client):
    if client.name.casefold() in {"_forever_", "_classic_beta_"} or (client.parent / ".build.info").is_file():
        if client.parent.name or (client.parent / ".build.info").is_file():
            return client.parent
    return client


def backup_store(client):
    game = game_root(client)
    if not game.name:
        raise ValueError("La instalación ocupa la raíz de la unidad. Usa una carpeta de juego para conservar copias externas en la misma unidad.")
    folder = "RutaXP-Suite-Backups"
    if game.name.casefold() == folder.casefold():
        folder += "-External"
    store = game.parent / folder / game.name
    return store / client.name if client != game else store


def backup_path(path):
    # A Windows 8.3 name can resolve to a longer spelling of the same directory.
    # Check the actual entries, including parents of a not-yet-created backup.
    if ".." in path.parts:
        raise ValueError("La ruta de copias de RutaXP contiene un componente '..'.")
    for entry in (path, *path.absolute().parents):
        try:
            info = entry.lstat()
        except FileNotFoundError:
            continue
        if stat.S_ISLNK(info.st_mode) or getattr(info, "st_file_attributes", 0) & stat.FILE_ATTRIBUTE_REPARSE_POINT:
            raise ValueError("La carpeta de copias de RutaXP contiene un enlace o junction.")
    return path


def find_native_sources(client, *, required=LOCAL_COMPOSE_MODULES, versions=None, validate=None):

    def headers(toc):
        try:
            with toc.open(encoding="utf-8-sig") as stream:
                return composer.lines_and_metadata("".join(line for line in stream if line.lstrip().startswith("##")))[1]
        except (OSError, UnicodeError):
            return {}

    def usable_native(name, toc):
        return (toc.is_file() and (versions is None or headers(toc).get("Version") == versions[name])
                and (validate is None or validate(name, toc.parent)))

    addons = client / "Interface/AddOns"
    roots = {}
    candidates = INSTALL_VERSIONS
    integrated = [addons / "RutaXP"]
    for name in candidates:
        if usable_native(name, addons / name / (name + ".toc")):
            roots[name] = addons / name
    external = backup_store(client)
    if len(roots) != len(candidates):
        transactions = [tx for store in (external, client / "RutaXP-Suite-Backups") if backup_path(store).is_dir()
                        for tx in store.iterdir()]
        for tx in sorted(transactions, key=lambda p: p.name, reverse=True):
            if (not re.fullmatch(r"\d{17}-[0-9a-f]{32}", tx.name)
                    or not backup_path(tx / "committed").is_file() or (tx / "restoring").exists() or (tx / "restored").exists()):
                continue
            rows = json.loads(backup_path(tx / "plan.json").read_text(encoding="utf-8-sig"))["rows"]
            for index, row in enumerate(rows):
                dest = row.get("dest", "")
                if dest == "Interface/AddOns/RutaXP" or re.fullmatch(r"Interface/AddOns/\.RutaXP\.backup\.[0-9a-f]{32}", dest):
                    integrated.append(backup_path(tx / "prior" / str(index)))
                for name in candidates:
                    if name not in roots and dest == f"Interface/AddOns/{name}":
                        original = tx / "prior" / str(index)
                        if usable_native(name, backup_path(original / (name + ".toc"))):
                            roots[name] = original
            if len(roots) == len(candidates):
                break
    # The 0.7 updater may have placed an earlier integrated installation in
    # one of its named backups before handing control to the suite installer.
    if len(roots) != len(candidates):
        integrated.extend(sorted((backup_path(p) for store in (external, addons) for p in store.glob(".RutaXP.backup.*")
                                  if re.fullmatch(r"\.RutaXP\.backup\.[0-9a-f]{32}", p.name)),
                                 key=lambda p: p.stat().st_mtime, reverse=True))
    for installed in integrated:
        if len(roots) == len(candidates):
            break
        if not (installed / "manifest.sha256").is_file() or not (installed / "RutaXP.toc").is_file():
            continue
        toc = installed / "RutaXP.toc"
        meta = headers(toc) if versions is not None else composer.lines_and_metadata(toc.read_text(encoding="utf-8-sig"))[1]
        embedded = {name.strip() for name in meta.get("X-RutaXP-Embedded", "").split(",")}
        if meta.get("X-RutaXP-Journey-UI"):
            embedded.add("Journey")
        for name in candidates:
            version_key = "X-RutaXP-Journey-UI" if name == "Journey" else f"X-{name}-Version"
            if versions is not None and meta.get(version_key) != versions[name]:
                continue
            if (name not in roots and name in embedded and (installed / "Modules" / name).is_dir()
                    and (validate is None or validate(name, installed))):
                roots[name] = installed
    missing = [name for name in required if name not in roots]
    if missing:
        raise ValueError("Instala primero " + " y ".join(missing) + " en " + str(addons) + ".")
    return roots


def compose_bundle(client, destination, cache):
    destination = destination.resolve()
    if destination.is_relative_to(game_root(client).resolve()):
        raise ValueError("Elige un destino para el ZIP fuera de la instalación del juego.")
    roots = find_native_sources(client)
    return composer.compose(resources() / "RutaXP", roots, destination)


def activate(client, archive=None, *, prepared=None):
    script = resources() / "tools/Install-Suite.ps1"
    powershell = Path(os.environ.get("SystemRoot", "C:/Windows")) / "System32/WindowsPowerShell/v1.0/powershell.exe"
    args = [str(powershell), "-NoLogo", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass",
            "-File", str(script), "-Client", str(client)]
    if prepared is not None:
        args += ["-PreparedDirectory", str(prepared.resolve(strict=True)), "-IncludeLFG"]
    elif archive is not None:
        args += ["-Archive", str(archive.resolve(strict=True))]
    else:
        args += ["-Restore"]
    # Install-Suite verifies the selected client and that WoW is closed both
    # before the transaction and immediately before switching directories.
    process = subprocess.run(args, cwd=resources(), capture_output=True, text=True,
                             errors="replace", creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
    if process.returncode:
        detail = next((line.strip() for line in process.stderr.splitlines() if line.strip()), "")
        raise RuntimeError(detail or "No se ha podido completar la instalación.")
    return process.stdout.strip()


def legacy_suite_intact(client, record, root):
    """Older launchers pass identical arguments for Update and Repair. Honour both."""
    addons = client / "Interface/AddOns"
    addon = addons / "RutaXP"
    toc = (addon / "RutaXP.toc").read_text(encoding="utf-8-sig")
    metadata = composer.lines_and_metadata(toc)[1]
    if (metadata.get("X-RutaXP-Journey-UI") != INSTALL_VERSIONS["Journey"]
            or any(metadata.get(f"X-{name}-Version") != version
                   for name, version in INSTALL_VERSIONS.items() if name != "Journey")):
        return False
    entries = {}
    with (addon / "manifest.sha256").open(encoding="utf-8") as stream:
        if stream.readline().rstrip() != "# RutaXP " + record["version"]:
            return False
        for row in stream:
            match = re.fullmatch(r"([a-f0-9]{64})  (.+)", row.rstrip("\r\n"))
            if not match:
                return False
            digest, name = match.groups()
            if name in entries or any(part in ("", ".", "..") or composer.INVALID_WINDOWS_PART.search(part)
                                      for part in name.replace("\\", "/").split("/")):
                return False
            path = addon / name
            if not path.resolve().is_relative_to(addon.resolve()) or release_deltas.sha(path.read_bytes()) != digest:
                return False
            entries[name] = digest
    if ("RutaXP.toc" not in entries or any(entries.get(name) != expected
            for name, expected in record["files"].items() if name != "RutaXP.toc")):
        return False
    for component in ("OpenMap/Core.lua", "ForeverDungeonJournal/Core/Journal.lua", "Journey/ui/UI.lua",
                      "Journey/ui/TaskDetailContainers.lua", "Journey/lib/TomCats/Arrows.lua"):
        if "Modules/" + component not in entries:
            return False
    for package in ("LFGForever", "LFGForeverLanguageSpanish"):
        with ZipFile(root / "tools/vendor/lfg-forever" / (package + ".zip")) as archive:
            for info in archive.infolist():
                if not info.is_dir() and (addons / info.filename).read_bytes() != archive.read(info):
                    return False
    return True


def update_existing(client, report):
    root = resources()
    bridge = root / "tools/RutaXPDelta.exe"
    addon = client / "Interface/AddOns/RutaXP"
    if not bridge.is_file() or not (addon / "RutaXP.toc").is_file():
        return None
    def record_for(folder):
        toc = (folder / "RutaXP.toc").read_text(encoding="utf-8-sig")
        version = composer.lines_and_metadata(toc)[1].get("Version", "")
        if not release_deltas.VERSION.fullmatch(version):
            return None
        record = root / release_deltas.CATALOG / (version + ".json")
        return json.loads(record.read_bytes()) if record.is_file() else None
    try:
        old = record_for(addon)
    except ValueError:
        return None  # An unreadable local TOC requires a complete reconstruction.
    new = record_for(root / "RutaXP")
    if not old or not new or old["recipe"] != new["recipe"]:
        return None
    if tuple(map(int, old["version"].split("."))) > tuple(map(int, new["version"].split("."))):
        raise ValueError("El constructor es anterior a la versión instalada.")
    report("Comprobando la instalación existente de RutaXP…")
    try:
        if not legacy_suite_intact(client, old, root):
            return None
    except (FileNotFoundError, UnicodeError):
        return None
    if old["version"] == new["version"]:
        # A legacy repair may be restarting a transaction interrupted after the
        # manifest swap. Let the transaction manager finish its recovery first.
        for plan in backup_path(backup_store(client)).glob("*/plan.json"):
            tx = plan.parent
            if not (tx / "restored").exists() and ((tx / "restoring").exists() or not (tx / "committed").exists()):
                return None
        return f'RutaXP {new["version"]} ya está al día.'
    with tempfile.TemporaryDirectory(prefix="RutaXP-cambios-") as workspace:
        patch = Path(workspace) / "delta.zip"
        release_deltas.write_delta(root, old, new, patch)
        report("Aplicando los archivos que han cambiado…")
        result = subprocess.run([str(bridge), str(addon.parent), str(patch), old["version"], new["version"]],
                                capture_output=True, creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        if result.returncode == 3:
            return None
        if result.returncode:
            raise RuntimeError(result.stderr.decode("utf-8", "replace").strip() or "Ha fallado la actualización incremental.")
    return f'RutaXP {new["version"]} actualizada.'


def run(client, cache, output=None, restore=False, archive=None, compose_only=False, report=print, full=False):
    if restore:
        return activate(client)
    if archive:
        return activate(client, archive)
    if compose_only or output:
        destination = output or (Path.cwd() / "RutaXP-personal.zip")
        compose_bundle(client, destination, cache)
        return f"Paquete preparado en {destination.resolve()}" if compose_only else activate(client, destination)
    installed = install_suite(client, cache, report, full)
    return f"{installed}\n{refresh_market(client, report)}"


def refresh_market(client, report):
    report("Consultando precios aproximados de la subasta en Umbral…")
    try:
        result = market_prices.sync_market_prices(client / "Interface/AddOns")
    except (OSError, RuntimeError, ValueError) as exc:
        return f"Precios pendientes de actualizar. Puedes reintentar con la opción 1. {exc}"
    if result.busy:
        return "Otra sincronización de precios ya está en curso."
    if result.errors:
        summary = (f"Subastas actualizadas: {result.updated}. En caché: {result.cached}."
                   if result.updated or result.cached else "Precios pendientes de actualizar.")
        return summary + " Puedes reintentar con la opción 1. " + "; ".join(
            f"{key}: {reason}" for key, reason in result.errors.items())
    return f"Precios de mercado disponibles. Subastas actualizadas: {result.updated}. En caché: {result.cached}."


def install_suite(client, cache, report, full):
    if not full:
        result = update_existing(client, report)
        if result is not None:
            return result
    def usable(name, source):
        backup_path(source)
        try:
            composer.validate_module_source(name, source)
        except (OSError, ValueError) as exc:
            report(f"La copia local de {name} no se puede usar. Buscando otra copia… {exc}")
            return False
        return True

    store = backup_path(backup_store(client))
    roots = find_native_sources(client, required=(), versions=INSTALL_VERSIONS, validate=usable)
    store.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix=".RutaXP-stage-", dir=store) as work:
        prepared = Path(work) / "RutaXP"
        with ExitStack() as downloads:
            for name in INSTALL_VERSIONS:
                if name not in roots:
                    roots[name] = downloads.enter_context(official_sources.acquire(name, cache, report))
            report("Preparando las guías de RutaXP…")
            composer.prepare_directory(resources() / "RutaXP", roots, prepared, report)
        report("Verificando los archivos e instalando la suite…")
        return activate(client, prepared=prepared)


def show_window(client, cache):
    import tkinter as tk
    from tkinter import filedialog, messagebox, ttk

    window = tk.Tk()
    window.title("Instalar RutaXP")
    window.resizable(True, False)
    frame = ttk.Frame(window, padding=16)
    frame.grid(sticky="ew")
    window.columnconfigure(0, weight=1)
    frame.columnconfigure(0, weight=1)
    location = tk.StringVar(value=str(client) if client else "")
    status = tk.StringVar(value="Cierra WoW antes de instalar o restaurar.")
    ttk.Label(frame, text="Carpeta de World of Warcraft Forever").grid(row=0, column=0, columnspan=2, sticky="w")
    entry = ttk.Entry(frame, textvariable=location, width=64)
    entry.grid(row=1, column=0, sticky="ew", pady=6)

    def browse():
        path = filedialog.askdirectory(parent=window, initialdir=location.get() or str(Path.home()))
        if path:
            location.set(path)

    browse_btn = ttk.Button(frame, text="Examinar…", command=browse)
    browse_btn.grid(row=1, column=1, padx=(6, 0))
    ttk.Label(frame, textvariable=status, wraplength=520).grid(row=2, column=0, columnspan=2, sticky="w", pady=8)
    actions = ttk.Frame(frame)
    actions.grid(row=3, column=0, columnspan=2, sticky="e")
    queue = Queue()
    running = False

    def start(restore):
        nonlocal running
        if running:
            return
        try:
            path = client_from(location.get()) if location.get().strip() else None
            if path is None:
                raise ValueError("Selecciona la carpeta de WoW Forever.")
        except (OSError, ValueError) as exc:
            messagebox.showerror("RutaXP", str(exc), parent=window)
            return
        if restore and not messagebox.askyesno("Restaurar RutaXP",
                "¿Quieres recuperar los addons y los ajustes anteriores a la integración?", parent=window):
            return
        running = True
        for widget in (install_btn, restore_btn, browse_btn, entry):
            widget.configure(state="disabled")
        status.set("Restaurando los addons…" if restore else "Preparando la suite…")

        def worker():
            try:
                msg = run(path, cache, restore=restore, report=lambda text: queue.put(("progress", text)))
                queue.put(("done", msg))
            except Exception as exc:
                queue.put(("error", str(exc)))

        threading.Thread(target=worker, daemon=False).start()
        window.after(150, poll)

    def poll():
        nonlocal running
        try:
            while True:
                kind, text = queue.get_nowait()
                status.set(text)
                if kind != "progress":
                    running = False
                    for widget in (install_btn, restore_btn, browse_btn, entry):
                        widget.configure(state="normal")
                    if kind == "error":
                        messagebox.showerror("RutaXP", text, parent=window)
                    return
        except Empty:
            window.after(150, poll)

    install_btn = ttk.Button(actions, text="Instalar o actualizar", command=lambda: start(False))
    install_btn.pack(side="left")
    restore_btn = ttk.Button(actions, text="Restaurar addons anteriores", command=lambda: start(True))
    restore_btn.pack(side="left", padx=(8, 0))
    window.protocol("WM_DELETE_WINDOW", lambda: None if running else window.destroy())
    window.mainloop()


def relocate_if_inside_addon(client, argv, gui):
    if not getattr(sys, "frozen", False):
        return False
    executable = Path(sys.executable).resolve()
    folder = executable.parent
    if folder.name.casefold() != "rutaxp" or folder.parent.name.casefold() != "addons":
        return False
    stable = settings_root() / "Suite/Instaladores" / hashlib.sha256(executable.read_bytes()).hexdigest()
    stable.mkdir(parents=True, exist_ok=True)
    copy = stable / executable.name
    if not copy.exists() or copy.read_bytes() != executable.read_bytes():
        with tempfile.NamedTemporaryFile(dir=stable, delete=False) as stream:
            temporary = Path(stream.name)
        try:
            shutil.copyfile(executable, temporary)
            temporary.replace(copy)
        finally:
            temporary.unlink(missing_ok=True)
    arguments = list(argv)
    if client is None:
        arguments.extend(["--client", str(client_from(folder.parent))])
    if gui and "--gui" not in arguments:
        arguments.append("--gui")
    # The onefile bootstrap waits for its Python child. Releasing the
    # bootstrap's executable handle permits the transaction to move RutaXP.
    arguments.extend(["--wait-launcher", str(os.getppid())])
    env = {**os.environ, "PYINSTALLER_RESET_ENVIRONMENT": "1"}
    subprocess.Popen([str(copy), *arguments], cwd=stable, env=env)
    return True


def wait_for_launcher(pid):
    import ctypes
    from ctypes import wintypes
    kernel = ctypes.windll.kernel32
    kernel.OpenProcess.argtypes = (wintypes.DWORD, wintypes.BOOL, wintypes.DWORD)
    kernel.OpenProcess.restype = wintypes.HANDLE
    kernel.WaitForSingleObject.argtypes = (wintypes.HANDLE, wintypes.DWORD)
    kernel.CloseHandle.argtypes = (wintypes.HANDLE,)
    handle = kernel.OpenProcess(0x100000, False, pid)
    if handle:
        try:
            if kernel.WaitForSingleObject(handle, 30000) != 0:
                raise RuntimeError("Cierra el primer instalador y vuelve a abrir la copia de RutaXP.")
        finally:
            kernel.CloseHandle(handle)


def main(argv=None):
    argv = list(sys.argv[1:] if argv is None else argv)
    parser = argparse.ArgumentParser(description="Instala las guías de RutaXP con OpenMap, el diario de mazmorras y la interfaz de Journey.")
    paths = parser.add_mutually_exclusive_group()
    paths.add_argument("--client", type=Path)
    paths.add_argument("--addons", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--compose-only", action="store_true", help="Prepara el ZIP sin instalar.")
    mode.add_argument("--restore", action="store_true", help="Restaura los addons anteriores.")
    mode.add_argument("--archive", type=Path, help="Instala un paquete personal preparado previamente.")
    mode.add_argument("--gui", action="store_true")
    mode.add_argument("--market-only", action="store_true", help="Actualiza solo los precios aproximados de la subasta.")
    parser.add_argument("--output", type=Path)
    parser.add_argument("--cache", type=Path, default=settings_root() / "Suite/Descargas")
    parser.add_argument("--wait-launcher", type=int, help=argparse.SUPPRESS)
    parser.add_argument("--full", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args(argv)
    gui = args.gui or not argv
    try:
        path = args.addons or args.client
        client = client_from(path) if path else None
        if args.wait_launcher and sys.platform == "win32":
            wait_for_launcher(args.wait_launcher)
        if not args.compose_only and not args.market_only and relocate_if_inside_addon(client, argv, gui):
            return 0
        client = client or detect_client()
        if gui:
            show_window(client, args.cache)
        elif client:
            # The desktop installer reads a pipe. Show each completed phase while
            # the helper is running, including when an older launcher invokes it.
            for stream in (sys.stdout, sys.stderr):
                if hasattr(stream, "reconfigure") and not stream.isatty():
                    stream.reconfigure(encoding="utf-8", line_buffering=True)
            if args.market_only:
                print(refresh_market(client, print))
            else:
                print(run(client, args.cache, args.output, args.restore, args.archive, args.compose_only, full=args.full))
        else:
            raise ValueError("Indica la ruta de WoW Forever con --client o --addons.")
        return 0
    except (OSError, RuntimeError, ValueError) as exc:
        if gui:
            from tkinter import messagebox
            messagebox.showerror("Instalar RutaXP", str(exc))
        else:
            print(str(exc), file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
