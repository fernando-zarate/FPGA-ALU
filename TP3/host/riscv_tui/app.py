"""Textual dashboard. Exactly one bounded backend transaction runs at a time."""

import asyncio
from datetime import datetime
from pathlib import Path

from rich.text import Text
from textual import events
from textual.app import App, ComposeResult
from textual.binding import Binding
from textual.containers import Grid, Horizontal, Vertical, VerticalScroll
from textual.screen import ModalScreen
from textual.widgets import Button, DataTable, DirectoryTree, Footer, RichLog, Static, TabbedContent, TabPane, TextArea

from .assembler import assemble, disassemble
from .backend import Demo, SAMPLE
from .initial import INITIAL_SAMPLE, parse_initial_registers
from .protocol import CommandRejected, Snapshot, Telemetry


class Confirm(ModalScreen[bool]):
    BINDINGS = [("escape", "cancel", "Cancel")]
    DEFAULT_CSS = """
    Confirm { align: center middle; background: #000000 65%; }
    Confirm > Vertical { width: 68; max-width: 95%; height: auto;
        border: thick #ffbd69; background: #142330; padding: 1 2; }
    Confirm Static { height: auto; margin-bottom: 1; }
    Confirm Horizontal { height: 3; align-horizontal: right; }
    Confirm Button { margin-left: 1; }
    """

    def __init__(self, message: str):
        super().__init__()
        self.message = message

    def compose(self) -> ComposeResult:
        with Vertical():
            yield Static(self.message)
            with Horizontal():
                yield Button("Cancel", id="cancel")
                yield Button("Confirm", variant="warning", id="confirm")

    def on_mount(self) -> None:
        self.query_one("#cancel", Button).focus()

    def on_button_pressed(self, event: Button.Pressed) -> None:
        event.stop()
        self.dismiss(event.button.id == "confirm")

    def action_cancel(self) -> None:
        self.dismiss(False)


class ProgramPicker(ModalScreen[Path | None]):
    """Choose an assembly source file from the project programs directory."""

    BINDINGS = [("escape", "cancel", "Cancel")]
    DEFAULT_CSS = """
    ProgramPicker { align: center middle; background: #000000 65%; }
    ProgramPicker > Vertical { width: 76; height: 80%; max-width: 95%;
        border: thick #258995; background: #142330; padding: 1 2; }
    ProgramPicker Static { height: auto; margin-bottom: 1; }
    ProgramPicker DirectoryTree { height: 1fr; border: round #34516a; }
    ProgramPicker Horizontal { height: 3; align-horizontal: right; }
    ProgramPicker Button { margin-left: 1; }
    """

    def __init__(self, programs_dir: Path):
        super().__init__()
        self.programs_dir = programs_dir

    def compose(self) -> ComposeResult:
        with Vertical():
            yield Static(f"Select an .asm program from {self.programs_dir}")
            yield DirectoryTree(str(self.programs_dir), id="program-tree")
            with Horizontal():
                yield Button("Cancel", id="cancel")

    def on_mount(self) -> None:
        self.query_one("#program-tree", DirectoryTree).focus()

    def on_directory_tree_file_selected(self, event: DirectoryTree.FileSelected) -> None:
        event.stop()
        path = Path(str(event.path))
        if path.suffix.lower() != ".asm":
            self.notify("Select an .asm file", severity="warning")
            return
        self.dismiss(path)

    def action_cancel(self) -> None:
        self.dismiss(None)


class DebugApp(App):
    TITLE = "TP3 / RV64 LAB"
    ENABLE_COMMAND_PALETTE = False
    CSS = """
    Screen { background: #09121d; color: #d6e4ef; }
    #brand { height: 1; background: #173044; color: #65e4eb; text-style: bold; padding: 0 1; }
    #status { height: 2; padding: 0 1; color: #ffbd69; }
    #toolbar { height: 6; grid-size: 3 2; grid-columns: 1fr 1fr 1fr; grid-rows: 3 3; }
    #toolbar Button { width: 100%; min-width: 12; height: 3; }
    TabbedContent { height: 1fr; }
    TabPane { padding: 0 1; }
    #stages { height: 9; grid-size: 5 1; grid-columns: 1fr 1fr 1fr 1fr 1fr; }
    .stage { border: round #258995; padding: 0 1; height: 9; color: #cceef1; }
    #mem, #wb { border: round #c59350; }
    #inspector { height: auto; min-height: 7; border: round #34516a; padding: 0 1; }
    .note { height: auto; color: #91a6b9; padding: 0 1; margin: 1 0; }
    #registers { height: 1fr; }
    #decimal { height: 3; width: 34; }
     #editor { height: 10; border: round #258995; }
    #program-file-actions { height: 3; }
    #program-file-actions Button { width: 1fr; }
    #selected-program { height: 1; color: #91a6b9; padding: 0 1; }
    #initial-values { height: 6; border: round #c59350; }
    #listing { height: 10; }
    #program-actions, #initial-actions { height: 3; }
    #program-actions Button, #initial-actions Button { width: 1fr; }
    #upload-note { height: auto; color: #ffbd69; }
    #log { height: 5; border-top: solid #34516a; background: #0d1b28; padding: 0 1; }
    #memory-table { height: 1fr; }
    #hazard-panel { height: auto; border: round #c59350; padding: 0 1; margin: 0 0 1 0; }
    #counter-panel { height: auto; border: round #258995; padding: 0 1; }
    .compact #stages { height: 45; grid-size: 1 5; grid-columns: 1fr; grid-rows: 9 9 9 9 9; }
    """
    BINDINGS = [
        Binding("f9", "connect", "Connect"),
        Binding("f5", "step", "Step cycle"),
        Binding("f6", "run", "Run"),
        Binding("f7", "snapshot", "Pause/dump"),
        Binding("f8", "reset", "Reset"),
        Binding("ctrl+p", "assemble", "Preview", priority=True),
        Binding("ctrl+u", "upload", "Upload", show=False, priority=True),
        Binding("ctrl+q", "quit", "Quit", priority=True),
        Binding("ctrl+c", "quit", "Quit", show=False, priority=True),
    ]

    def __init__(self, backend):
        super().__init__()
        self.backend = backend
        self.demo = isinstance(backend, Demo)
        self.connected = False
        self.busy = False
        self.quitting = False
        self.stale = False
        self.snapshot: Snapshot | None = None
        self.telemetry: Telemetry | None = None
        self.previous: Snapshot | None = None
        self.signed = False
        self.steps = 0
        self._closing = False
        self._transaction_task: asyncio.Task | None = None

    def compose(self) -> ComposeResult:
        yield Static("TP3 / RV64 LAB     RISC-V · 64-BIT · FIVE-STAGE PIPELINE", id="brand")
        yield Static(id="status")
        with Grid(id="toolbar"):
            yield Button("Connect · F9", id="connect", variant="primary")
            yield Button("Step cycle · F5", id="step")
            yield Button("Run · F6", id="run", variant="success")
            yield Button("Pause / dump · F7", id="snapshot", variant="primary")
            yield Button("Reset · F8", id="reset", variant="warning")
            yield Button("Quit · Ctrl+Q", id="quit")
        with TabbedContent():
            with TabPane("Pipeline", id="pipeline-tab"):
                with VerticalScroll():
                    with Grid(id="stages"):
                        for stage in ("IF", "ID", "EX", "MEM", "WB"):
                            yield Static(id=stage.lower(), classes="stage")
                    yield Static(id="inspector")
                    yield Static("STEP = one clock cycle, not one instruction. Controls and hazard state are shown on the Control tab; data memory on the Memory tab.", classes="note")
            with TabPane("Memory", id="memory-tab"):
                yield DataTable(id="memory-table", cursor_type="none", zebra_stripes=True)
            with TabPane("Control / Hazards", id="control-tab"):
                with VerticalScroll():
                    yield Static(id="hazard-panel")
                    yield Static(id="counter-panel")
                    yield Static("Forwarding source: ID = register file, MEM = EX/MEM, WB = MEM/WB or WB→ID.\nCounters count enabled cycles only and reset with the CPU.", classes="note")
            with TabPane("Registers", id="register-tab"):
                yield Button("Decimal: unsigned (toggle)", id="decimal")
                yield DataTable(id="registers", cursor_type="row", zebra_stripes=True)
            with TabPane("Program", id="program-tab"):
                with VerticalScroll():
                    yield Static("RV64 subset · max 64 words · labels supported.\n"
                                 "R: ADD SUB SLL SRL SRA SLT SLTU XOR OR AND\n"
                                 "I: ADDI ANDI ORI XORI SLTI SLTIU SLLI SRLI SRAI · LUI\n"
                                 "M: LB LH LW LBU LHU · SB SH SW\n"
                                  "C: BEQ BNE JAL JALR · HALT (0x0000000b)\n"
                                  "Example:  LW x1, 4(x2)   BEQ x1, x2, label   label:", classes="note")
                    with Horizontal(id="program-file-actions"):
                        yield Button("Select File", id="select-program", variant="primary")
                        yield Static("No file selected · choose from programs/ or edit the source below.", id="selected-program")
                    yield TextArea(SAMPLE, id="editor", show_line_numbers=True, soft_wrap=False)
                    yield Static("Initial register values · x1..x31 = decimal / hex; empty = all zeros.\n"
                                 "Editing does nothing until confirmed. Unlisted registers reset to zero.", classes="note")
                    yield TextArea(INITIAL_SAMPLE, id="initial-values", show_line_numbers=True, soft_wrap=False)
                    with Horizontal(id="program-actions"):
                        yield Button("Assemble / preview · Ctrl+P", id="assemble", variant="primary")
                        yield Button("Replace IMEM + init · Ctrl+U", id="upload", variant="warning")
                    with Horizontal(id="initial-actions"):
                        yield Button("Reset + initialize (retain IMEM)", id="initialize", variant="warning")
                    yield Static(id="upload-note")
                    yield DataTable(id="listing", cursor_type="row", zebra_stripes=True)
            with TabPane("Guide", id="guide-tab"):
                with VerticalScroll():
                    yield Static(
                        "[bold cyan]SAFE LAB WORKFLOW[/]\n\n"
                        "1. Connect opens the port only; it never runs or resets the board.\n"
                        "2. Pause / dump sends HALT, waits for ACK, then reads a coherent snapshot.\n"
                        "3. STEP advances one cycle. RUN makes the displayed snapshot stale.\n"
                        "4. Pause / dump again to refresh; no dumps are sent while running.\n\n"
                        "[bold #ffbd69]DESTRUCTIVE OPERATIONS[/]\n"
                        "Reset clears registers, PC and pipeline latches; IMEM survives.\n"
                         "Replace IMEM + init resets before/after loading, then applies initial values.\n"
                         "Reset + initialize retains IMEM, clears all CPU state, then applies values.\n"
                         "Program-tab values default to x1=7, x2=5; nothing is applied by typing.\n"
                        "Uninitialized or old IMEM can execute; fetching wraps every 256 bytes.\n\n"
                        "[bold cyan]HONEST LIMITS[/]\n"
                         "RV64 subset: 32 instructions + HALT (0x0000000b). Initial values use command 06.\n"
                         "Instruction HALT drains the pipeline; UART pause (00) is resumable and distinct.\n"
                         "Control/hazard and memory tabs need command 08; rebuild the bitstream first.\n"
                         "Initialization is allowed only after RESET and before any STEP/RUN.\n"
                         "HALT never reopens that window. Reset alone still clears every register.\n"
                         "DEMO startup seeds are synthetic; confirmed initial values also work on rebuilt RTL.\n"
                         "Demo is not timing/RTL validation. Old bitstreams require regeneration.\n"
                         "RX simulation passed; physical board validation is pending. Upload stays blocked by default.\n"
                          "--allow-hardware-upload gates both IMEM and initial-register writes; ACK is not IMEM readback.\n\n"
                        "After timeout/bad frame the host disconnects: synchronization is unknown.\n"
                        "A physical board reset/reconnect may be required. Upload may be partial.\n\n"
                        "Use Tab / Shift+Tab to focus, Enter to activate buttons, arrow keys to scroll.\n"
                        "Only function/Ctrl shortcuts control execution; typing ADD cannot step/run.",
                        classes="note",
                    )
        yield RichLog(id="log", wrap=True, highlight=False, markup=False, max_lines=300)
        yield Footer()

    def on_mount(self) -> None:
        table = self.query_one("#registers", DataTable)
        for key, label, width in (("reg", "Register", 8), ("hex", "Hex / 64-bit", 16),
                                  ("dec", "Decimal", 20), ("delta", "Δ", 2)):
            table.add_column(label, key=key, width=width)
        for index in range(32):
            table.add_row(f"x{index:02}", "—", "—", "", key=str(index))
        listing = self.query_one("#listing", DataTable)
        listing.add_columns("Line", "Byte addr", "Word", "Assembly")
        mem = self.query_one("#memory-table", DataTable)
        mem.add_columns("Addr", "+0 +1 +2 +3 +4 +5 +6 +7", "ASCII")
        self.set_class(self.size.width < 120, "compact")
        self.event_log("DEMO: synthetic registers x1=7, x2=5; no hardware validation." if self.demo
                 else "FPGA disconnected. Connect sends no debug commands; use Pause / dump next.")
        self.render_state()

    def on_resize(self, event: events.Resize) -> None:
        self.set_class(event.size.width < 120, "compact")

    def event_log(self, message: str) -> None:
        if not self._closing:
            self.query_one("#log", RichLog).write(f"{datetime.now():%H:%M:%S}  {message}")

    def render_state(self) -> None:
        if self._closing:
            return
        mode = "DEMO · SYNTHETIC" if self.demo else f"FPGA · {self.backend.port_name} · {self.backend.baud} 8N1"
        if not self.connected:
            state = "DISCONNECTED · no live data"
        elif self.backend.running:
            state = "RUNNING · snapshot STALE · use Pause / dump"
        elif self.backend.running is None:
            state = "CONNECTED · execution state unknown · request Pause / dump"
        elif self.stale:
            state = "PAUSED · snapshot STALE · refresh with Pause / dump"
        else:
            state = "PAUSED · coherent snapshot" if self.snapshot else "PAUSED · snapshot unavailable"
        if self.busy:
            state = "BUSY · transaction in progress; controls locked"
        if self.quitting:
            state = "CLOSING · waiting for transaction, then best-effort pause"
        self.query_one("#status", Static).update(f"{mode}\n{state}  |  Host STEP requests: {self.steps} (not total cycles)")
        self.query_one("#connect", Button).label = "Disconnect · F9" if self.connected else "Connect · F9"
        for name in ("connect", "step", "run", "snapshot", "reset", "upload", "initialize"):
            disabled = self.busy or self.quitting or (name != "connect" and not self.connected)
            if name in ("upload", "initialize") and not self.backend.allow_upload:
                disabled = True
            if name in ("step", "run", "upload", "initialize") and self.backend.running:
                disabled = True
            self.query_one(f"#{name}", Button).disabled = disabled
        note = ("Replacement resets twice and zero-fills IMEM tail, THEN applies initial values. Both actions require confirmation."
                if self.backend.allow_upload else
                 "FPGA writes BLOCKED: board validation pending. Rebuild bitstream; experimental CLI opt-in required.")
        self.query_one("#upload-note", Static).update(note)
        self.render_snapshot()

    def render_snapshot(self) -> None:
        snap = self.snapshot
        label = "STALE" if self.stale else "SNAPSHOT"
        values = ["PC —\nNo snapshot"] * 5
        if snap:
            values = [f"PC {pc:016X}" for pc in snap.pcs]
            values[0] += "\nInstruction: not exposed"
            values[1] += f"\nInstruction {snap.instruction:08X}"
            values[2] += f"\nA  {snap.operand_a:016X}\nB  {snap.operand_b:016X}\nrd x{snap.rd_ex}"
            values[3] += f"\nALU {snap.alu_mem:016X}\nrd x{snap.rd_mem}"
            values[4] += f"\nALU {snap.alu_wb:016X}\nrd x{snap.rd_wb}\nCommit enable: not exposed"
        for stage, value in zip(("IF", "ID", "EX", "MEM", "WB"), values):
            self.query_one(f"#{stage.lower()}", Static).update(Text(f"{stage} / {label}\n{value}"))
        inspector = "ID INSPECTOR\nNo snapshot. Connect, then Pause / dump."
        if snap:
            word = snap.instruction
            decoded = disassemble(word) or "unsupported/inert word"
            inspector = (f"ID INSPECTOR · {label}\n{decoded}   raw 0x{word:08X}\n"
                         f"funct7  {word >> 25:07b}   rs2  {word >> 20 & 31:05b}   rs1  {word >> 15 & 31:05b}\n"
                         f"funct3  {word >> 12 & 7:03b}       rd   {word >> 7 & 31:05b}   opcode {word & 127:07b}\n"
                         "Instruction HALT (0x0000000b) stops fetch and drains the pipeline.")
        self.query_one("#inspector", Static).update(Text(inspector))
        self.render_memory()
        self.render_control()
        table = self.query_one("#registers", DataTable)
        for index in range(32):
            value = snap.registers[index] if snap else None
            changed = bool(snap and self.previous and value != self.previous.registers[index])
            decimal = value - (1 << 64) if value is not None and self.signed and value & (1 << 63) else value
            table.update_cell(str(index), "hex", Text(f"{value:016X}" if value is not None else "—",
                                                    style="bold #ffbd69" if changed else "#65e4eb"))
            table.update_cell(str(index), "dec", str(decimal) if decimal is not None else "—")
            table.update_cell(str(index), "delta", "*" if changed else "")

    def render_memory(self) -> None:
        table = self.query_one("#memory-table", DataTable)
        table.clear()
        data = self.telemetry.memory if self.telemetry else None
        if data is None:
            table.add_row("—", "No data memory snapshot", "Use Pause / dump or Step")
            return
        for base in range(0, 1024, 8):
            chunk = data[base:base + 8]
            hexes = " ".join(f"{b:02X}" for b in chunk)
            ascii_ = "".join(chr(b) if 32 <= b < 127 else "." for b in chunk)
            table.add_row(f"{base:04X}", hexes, ascii_)

    def render_control(self) -> None:
        t = self.telemetry
        panel = self.query_one("#hazard-panel", Static)
        counters = self.query_one("#counter-panel", Static)
        if t is None:
            panel.update("Control / hazards\nNo telemetry. Pause / dump or Step to refresh.")
            counters.update("")
            return
        fwd = {0: "ID", 1: "MEM", 2: "WB"}

        def yn(b):
            return "1" if b else "0"

        valid = "".join(yn(b) for b in t.valid)
        state = ("RUNNING" if t.running else "HALTED" if t.halted else
                 "DRAINING" if t.draining else "PAUSED")
        panel.update(
            f"Pipeline / hazards · {state}\n"
            f"valid [ID EX MEM WB]: {valid}\n"
            f"stall (load-use): {yn(t.stall)}   redirect (flush): {yn(t.redirect)}   misaligned: {yn(t.misaligned)}\n"
            f"forward A: {fwd[t.forward_a]}   forward B: {fwd[t.forward_b]}   bypass A: {yn(t.bypass_a)}   bypass B: {yn(t.bypass_b)}\n"
            f"EX ctrl: RegWrite {yn(t.reg_write_ex)}  MemWrite {yn(t.mem_write_ex)}  MemToReg {yn(t.mem_to_reg_ex)}  ALUSrc {yn(t.alu_src_ex)}  funct3 {t.mem_func_ex}\n"
            f"jump: BEQ {yn(t.beq_ex)} BNE {yn(t.bne_ex)} JAL {yn(t.jal_ex)} JALR {yn(t.jalr_ex)}\n"
            f"EX A {t.operand_a:016X}  B {t.operand_b:016X}  target {t.target_ex:016X}"
        )
        counters.update(
            f"Counters (enabled cycles) · cycles {t.cycles}  stalls {t.stalls}  flushes {t.flushes}  forwards {t.forwards}"
        )

    def ready(self, connected: bool = True) -> bool:
        return not self.busy and not self.quitting and len(self.screen_stack) == 1 and (self.connected or not connected)

    def start(self, operation: str, words: list[int] | None = None, initial: dict[int, int] | None = None) -> None:
        if self.busy:
            return
        self.busy = True
        if operation in ("step", "run", "reset", "upload", "initialize"):
            self.stale = self.snapshot is not None
        self.render_state()
        self._transaction_task = asyncio.create_task(self.transact(operation, words, initial))

    async def transact(self, operation: str, words: list[int] | None, initial: dict[int, int] | None) -> None:
        try:
            if operation in ("disconnect", "quit"):
                await asyncio.to_thread(self.backend.close)
                self.connected = False
                self.snapshot = self.previous = None
                self.telemetry = None
            elif operation == "connect":
                await asyncio.to_thread(self.backend.connect)
                self.connected = True
                self.snapshot = self.previous = None
                self.telemetry = None
                self.steps = 0
                self.stale = False
            else:
                method = getattr(self.backend, operation)
                args = (words, initial) if operation == "upload" else (initial,) if operation == "initialize" else ()
                result = await asyncio.to_thread(method, *args)
                if isinstance(result, Snapshot):
                    self.previous, self.snapshot = self.snapshot, result
                    self.stale = False
                if operation == "step":
                    self.steps += 1
                if operation in ("reset", "upload", "initialize"):
                    self.steps = 0
                if operation == "run":
                    self.stale = True
                # Refresh control/hazard and memory telemetry after any coherent snapshot.
                if operation in ("step", "snapshot", "reset", "upload", "initialize"):
                    try:
                        self.telemetry = await asyncio.to_thread(self.backend.telemetry)
                    except Exception:
                        self.telemetry = None
            self.event_log(f"{operation.upper()} complete" + (" · no snapshot requested" if operation == "connect" else ""))
        except CommandRejected as error:
            self.stale = self.snapshot is not None
            self.event_log(f"REJECTED: {error}. Link synchronized; state may be partially initialized. Pause / dump to inspect.")
        except Exception as error:
            self.event_log(f"ERROR: {error}")
            # Never try to resynchronize by scanning or reusing a partial frame.
            try:
                await asyncio.to_thread(self.backend.close, False)
            except Exception:
                pass
            self.connected = False
            self.stale = True
            self.event_log("Disconnected; state/sync unknown. Board reset/reconnect may be needed; upload may be partial.")
        finally:
            self.busy = False
            self.render_state()
            if not self._closing:
                if operation == "quit":
                    self.exit()
                elif self.quitting:
                    self.start("quit")

    def action_connect(self) -> None:
        if self.ready(False):
            self.start("disconnect" if self.connected else "connect")

    def action_step(self) -> None:
        if self.ready() and not self.backend.running:
            self.start("step")

    def action_run(self) -> None:
        if self.ready() and not self.backend.running:
            self.start("run")

    def action_snapshot(self) -> None:
        if self.ready():
            self.start("snapshot")

    def action_reset(self) -> None:
        if self.ready():
            self.push_screen(Confirm("RESET CPU?\n\nRegisters, PC and pipeline latches will be destroyed.\nProgram memory is retained. Demo seeds are also cleared."),
                             lambda yes: self.start("reset") if yes else None)

    def preview(self):
        listing = self.query_one("#listing", DataTable)
        listing.clear()
        try:
            instructions = assemble(self.query_one("#editor", TextArea).text)
        except ValueError as error:
            self.event_log(f"ASSEMBLY ERROR: {error}; no writes sent.")
            return None
        for item in instructions:
            listing.add_row(str(item.line), f"{item.address:02X}", f"{item.word:08X}", item.text)
        self.event_log(f"ASSEMBLED {len(instructions)} ADD words · preview only, no writes")
        return [item.word for item in instructions]

    def action_assemble(self) -> None:
        if len(self.screen_stack) == 1:
            self.preview()

    def action_select_program(self) -> None:
        if len(self.screen_stack) != 1:
            return
        programs_dir = Path(__file__).resolve().parents[2] / "programs"
        if not programs_dir.is_dir():
            self.event_log(f"PROGRAM DIRECTORY NOT FOUND: {programs_dir}")
            return
        self.push_screen(ProgramPicker(programs_dir), self.load_selected_program)

    def load_selected_program(self, path: Path | None) -> None:
        if path is None:
            return
        programs_dir = (Path(__file__).resolve().parents[2] / "programs").resolve()
        try:
            resolved = path.resolve(strict=True)
            resolved.relative_to(programs_dir)
            if resolved.suffix.lower() != ".asm" or not resolved.is_file():
                raise ValueError("Select a regular .asm file inside programs/")
            source = resolved.read_text(encoding="utf-8")
        except (OSError, UnicodeError, ValueError) as error:
            self.event_log(f"PROGRAM LOAD ERROR: {error}")
            return
        self.query_one("#editor", TextArea).text = source
        self.query_one("#selected-program", Static).update(resolved.relative_to(programs_dir).as_posix())
        self.query_one("#listing", DataTable).clear()
        self.event_log(f"LOADED SOURCE {resolved.relative_to(programs_dir).as_posix()} · editor only; preview/upload separately")
        self.query_one("#editor", TextArea).focus()

    def action_upload(self) -> None:
        if not self.ready() or self.backend.running:
            return
        if not self.backend.allow_upload:
            self.event_log("WRITES BLOCKED: board validation pending; --allow-hardware-upload is experimental.")
            return
        words = self.preview()
        if words is not None:
            initial = self.initial_values()
            if initial is None:
                return
            warning = "\nEXPERIMENTAL FPGA upload: RX simulation passed; board validation pending. ACK does not verify stored data." if not self.demo else ""
            self.push_screen(Confirm(f"REPLACE IMEM + INITIALIZE?\n\nUpload {len(words)} words, zero-fill {64 - len(words)} unused words.\nReset before AND after: registers, PC and latches destroyed.\nThen apply {len(initial)} chosen initial values; all others zero.\nNo automatic run. Partial upload cannot be rolled back." + warning),
                             lambda yes: self.start("upload", words, initial) if yes else None)

    def initial_values(self) -> dict[int, int] | None:
        try:
            return parse_initial_registers(self.query_one("#initial-values", TextArea).text)
        except ValueError as error:
            self.event_log(f"INITIAL VALUES ERROR: {error}; no commands sent.")
            return None

    def action_initialize(self) -> None:
        if not self.ready() or self.backend.running:
            return
        if not self.backend.allow_upload:
            self.event_log("WRITES BLOCKED: experimental --allow-hardware-upload required on rebuilt hardware.")
            return
        initial = self.initial_values()
        if initial is not None:
            self.push_screen(Confirm(f"RESET + INITIALIZE?\n\nClear PC, pipeline latches and ALL registers; retain IMEM.\nThen apply {len(initial)} chosen initial values; all others zero.\nNo automatic run. Existing execution progress is destroyed."),
                             lambda yes: self.start("initialize", initial=initial) if yes else None)

    def on_button_pressed(self, event: Button.Pressed) -> None:
        name = event.button.id
        if name == "decimal":
            self.signed = not self.signed
            event.button.label = f"Decimal: {'signed' if self.signed else 'unsigned'} (toggle)"
            self.render_snapshot()
        elif name:
            action_name = "select_program" if name == "select-program" else name
            action = getattr(self, f"action_{action_name}", None)
            if action:
                action()

    def action_quit(self) -> None:
        if isinstance(self.screen, Confirm):
            self.screen.dismiss(False)
            self.call_after_refresh(self.action_quit)
            return
        self.quitting = True
        if self.busy:
            self.render_state()
        else:
            self.start("quit")

    async def on_unmount(self) -> None:
        # Test harness/external shutdown also waits for in-flight to_thread work.
        self._closing = True
        if self._transaction_task is not None and not self._transaction_task.done():
            await asyncio.shield(self._transaction_task)
        if self.connected:
            try:
                await asyncio.to_thread(self.backend.close)
            except Exception:
                pass
