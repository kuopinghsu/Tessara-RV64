"""Corrections of OpenRAM; hook.sh adds them to the copy of the compiler that run.sh uses.

Write enable.  OpenRAM drives w_en with one inverter sized for the number of data bits behind a NAND gate of minimum size, and ends the
pulse a fixed time after the replica bit line has fallen.  In freepdk45 the edge of w_en takes 0.3 ns, the write drivers are
on for about 0.15 ns, and nothing is written, however slow the clock is (circuit simulation with char.py).  Here
  - the inverter has three stages, sized for the wire across the array and the gates it drives;
  - w_en lasts for the whole low phase of the clock, so a slower clock gives a write more time.

16 words per row.  OpenRAM leaves too little space for four column address bits: on a read port the wires from the address
flip-flops run into the supply of the flip-flops, and the last of the 16 select lines into the inverters of the column decoder.
Here both channels get the space they need.  Layouts with up to 8 words per row do not change."""

def stages(load):
    """sizes of three inverters behind a minimum NAND3 (input 1.25 units) with equal effort; load in units of a minimum inverter"""
    f = max(load / 1.25, 1) ** 0.25; return [max(round(1.25 * f ** k), 1) for k in (1, 2, 3)]

def patch_pand3(cls, factory):
    one = cls.create_modules
    def create_modules(self):
        if not isinstance(self.size, (list, tuple)): return one(self)
        self.nand = factory.create(module_type="pnand3", height=self.height, add_wells=self.vertical)
        self.inv = factory.create(module_type="pdriver", size_list=list(self.size), height=self.height, add_wells=self.add_wells)
    cls.create_modules = create_modules

def patch_control(cls, factory, OPTS):
    modules = cls.add_modules
    def add_modules(self):
        modules(self); masks = self.word_size // OPTS.write_size if OPTS.write_size else 1
        gates = 1.25 * masks if masks > 1 else 2 * self.word_size           # NAND2 of the mask or enable pins of the write drivers
        wire = 0.2 / 0.36 * self.num_cols * factory.create(module_type=OPTS.bitcell).width      # 0.2 fF/um, 0.36 fF per unit
        self.wen_and = factory.create(module_type="pand3", size=stages(gates + wire), height=self.dff.height)
    def inputs(self): return ["we" if self.port_type == "rw" else "cs", "gated_clk_bar", "gated_clk_bar"]
    def create_wen_row(self):
        self.w_en_gate_inst = self.add_inst(name="w_en_and", mod=self.wen_and)
        self.connect_inst(inputs(self) + ["w_en", "vdd", "gnd"])
    def route_wen(self):
        self.connect_vertical_bus(zip(["A", "B", "C"], inputs(self)), self.w_en_gate_inst, self.input_bus)
        self.connect_output(self.w_en_gate_inst, "Z", "w_en")
    cls.add_modules, cls.create_wen_row, cls.route_wen = add_modules, create_wen_row, route_wen

def patch_sram(cls):
    place = cls.place_dffs
    def place_dffs(self):
        if self.col_addr_size > 3:
            for p in self.all_ports: self.data_bus_size[p] = max(self.data_bus_size[p], self.col_addr_bus_size[p] + self.data_bus_gap)
        place(self)
    cls.place_dffs = place_dffs

def patch_bank(cls):
    channel, route = cls.create_vertical_channel_route, cls.route_column_address_lines
    def route_column_address_lines(self, port):
        if self.col_addr_size <= 3 or port % 2 == 0: return route(self, port)
        self.create_vertical_channel_route = lambda nets, offset, stack: channel(self, nets, offset - type(offset)(3 * self.m2_pitch, 0), stack)
        try: route(self, port)
        finally: del self.create_vertical_channel_route
    cls.route_column_address_lines = route_column_address_lines
