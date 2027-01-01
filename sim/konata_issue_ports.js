// Hooks for the Konata 1.2.0 parser and pipeline viewer.
const issuePortTraces = new WeakMap();
const issuePortPanels = new WeakMap();
const defaultWidePorts = ["I0", "I1", "I2", "I3", "L0", "L1", "SA", "FP"];
const portNamePattern = /^(?:I\d+|L\d+|M\d+|SA|FP\d*)$/;
const portRowHeight = 17;
const portRulerHeight = 19;

function issuePortData(key) {
  let data = issuePortTraces.get(key);
  if (!data) {
    data = {layout: null, activity: new Map()};
    issuePortTraces.set(key, data);
  }
  return data;
}

function recordIssuePortLayout(key, label) {
  const prefix = "Issue ports: ";
  if (!label.startsWith(prefix)) return;
  const ports = label.slice(prefix.length).split(",").map(port => port.trim());
  if (ports.every(port => portNamePattern.test(port))) issuePortData(key).layout = [...new Set(ports)];
}

function recordIssuePortStart(key, stage, cycle) {
  if (!stage.startsWith("RR:")) return;
  const port = stage.slice(3).replace(/-(?:LD|SA)$/, "");
  if (!portNamePattern.test(port)) return;
  const {activity} = issuePortData(key);
  if (!activity.has(port)) activity.set(port, []);
  const cycles = activity.get(port);
  if (cycles.at(-1) !== cycle) cycles.push(cycle);
}

function issuePortRows(data) {
  if (!data) return [];
  const seen = [...data.activity.keys()];
  if (data.layout) return [...new Set([...data.layout, ...seen])];
  if (!seen.length) return [];
  // Older traces carry the port labels but no topology. Retain idle rows for the default core.
  if (!seen.includes("M0")) return [...new Set([...defaultWidePorts, ...seen])];
  const integers = seen.filter(port => port.startsWith("I")).map(port => Number(port.slice(1)));
  const width = Math.max(0, ...integers) + 1;
  return [...new Set([...Array.from({length: width}, (_, i) => "I" + i), "M0",
    ...seen.filter(port => port.startsWith("L")), "FP", ...seen])];
}

function issuePortLowerBound(cycles, target) {
  let lo = 0;
  let hi = cycles.length;
  while (lo < hi) {
    const mid = lo + Math.floor((hi - lo) / 2);
    if (cycles[mid] < target) lo = mid + 1;
    else hi = mid;
  }
  return lo;
}

function issuePortTickStep(width) {
  const ideal = Math.max(1, 72 / width);
  const decade = 10 ** Math.floor(Math.log10(ideal));
  return decade * [1, 2, 5, 10].find(factor => factor * decade >= ideal);
}

function issuePortLabels() {
  return r.jsxs("section", {
    hidden: true, className: "viewer-pane tessara-port-labels", "aria-label": "Issue port activity",
    onPointerDown: event => event.stopPropagation(),
    children: [
      r.jsx("button", {
        type: "button", "aria-expanded": true, className: "tessara-port-toggle",
        onClick: event => {
          const panel = issuePortPanels.get(event.currentTarget.closest(".viewer"));
          if (!panel) return;
          panel.collapsed = !panel.collapsed;
          panel.hover = null;
          drawIssuePortPanel(panel.pipeline, panel.metrics);
          panel.redraw();
        },
        children: "Issue ports ▾"
      }),
      r.jsx("div", {className: "tessara-port-names"})
    ]
  });
}

function issuePortTimeline() {
  return r.jsxs("section", {
    hidden: true, className: "viewer-pane tessara-port-timeline", "aria-label": "Issue port activity by cycle",
    onPointerDown: event => event.stopPropagation(),
    children: [
      r.jsxs("div", {className: "tessara-port-header", children: [
        r.jsxs("div", {className: "tessara-port-legend", children: [
          r.jsx("span", {className: "tessara-port-active", children: "Active"}),
          r.jsx("span", {className: "tessara-port-idle", children: "Idle"})
        ]}),
        r.jsx("output", {className: "tessara-port-status"})
      ]}),
      r.jsx("canvas", {
        "aria-label": "Issue port timeline aligned to pipeline cycles",
        ref: bindIssuePortCanvas
      })
    ]
  });
}

function bindIssuePortCanvas(canvas) {
  if (!canvas) return;
  canvas.addEventListener("pointermove", inspectIssuePort);
  canvas.addEventListener("pointerleave", clearIssuePortInspection);
}

function clearIssuePortInspection(event) {
  const panel = issuePortPanels.get(event.currentTarget.closest(".viewer"));
  if (!panel) return;
  panel.hover = null;
  updateIssuePortStatus(panel);
}

function inspectIssuePort(event) {
  const canvas = event.currentTarget;
  const panel = issuePortPanels.get(canvas.closest(".viewer"));
  if (!panel) return;
  const bounds = canvas.getBoundingClientRect();
  panel.hover = {x: event.clientX - bounds.left, y: event.clientY - bounds.top};
  updateIssuePortStatus(panel);
}

function updateIssuePortStatus(panel) {
  if (!panel.hover || panel.collapsed) {
    panel.status.textContent = panel.range;
    return;
  }
  const {x, y} = panel.hover;
  const row = Math.floor((y - portRulerHeight) / portRowHeight);
  const port = panel.ports[row];
  const start = Math.max(0, Math.floor(panel.left + x / panel.cycleWidth));
  const end = Math.min(panel.lastCycle + 1, Math.ceil(panel.left + (x + 1) / panel.cycleWidth));
  if (!port || end <= start) {
    panel.status.textContent = panel.range;
    return;
  }
  const cycles = panel.activity.get(port) ?? [];
  const active = issuePortLowerBound(cycles, start);
  if (panel.cycleWidth >= 1) {
    panel.status.textContent = `Cycle ${start.toLocaleString()} · ${port} ${cycles[active] === start ? "active" : "idle"}`;
  } else {
    const count = issuePortLowerBound(cycles, end) - active;
    panel.status.textContent = `${port} · ${count} active of ${end - start} cycles · ${start.toLocaleString()}–${(end - 1).toLocaleString()}`;
  }
}

function paintIssuePorts(canvas, width, height, left, cycleWidth, lastCycle, ports, activity, light) {
  const pixelRatio = window.devicePixelRatio || 1;
  const backingWidth = Math.ceil(width * pixelRatio);
  const backingHeight = Math.ceil(height * pixelRatio);
  if (canvas.width !== backingWidth) canvas.width = backingWidth;
  if (canvas.height !== backingHeight) canvas.height = backingHeight;
  const ctx = canvas.getContext("2d");
  if (!ctx) return;
  ctx.setTransform(pixelRatio, 0, 0, pixelRatio, 0, 0);
  const palette = light
    ? {outside: "#f5f7f9", idle: "#e3e8ee", active: "#2067b2", grid: "#738094", text: "#344256"}
    : {outside: "#202630", idle: "#353e4d", active: "#74b4ff", grid: "#7d8ba2", text: "#d6dfeb"};
  const right = left + width / cycleWidth;
  const firstCycle = Math.max(0, Math.floor(left));
  const lastVisible = Math.min(lastCycle, Math.ceil(right) - 1);
  const idleLeft = Math.max(0, -left * cycleWidth);
  const idleRight = Math.min(width, (lastCycle + 1 - left) * cycleWidth);
  ctx.fillStyle = palette.outside;
  ctx.fillRect(0, 0, width, height);
  for (let row = 0; row < ports.length; row++) {
    const y = portRulerHeight + row * portRowHeight + 1;
    if (idleRight <= idleLeft) continue;
    ctx.fillStyle = palette.idle;
    ctx.fillRect(idleLeft, y, idleRight - idleLeft, portRowHeight - 2);
    ctx.fillStyle = palette.active;
    const events = activity.get(ports[row]) ?? [];
    if (cycleWidth >= 1) {
      for (let i = issuePortLowerBound(events, firstCycle); events[i] <= lastVisible; i++) {
        ctx.fillRect((events[i] - left) * cycleWidth, y, Math.max(1, cycleWidth - 1), portRowHeight - 2);
      }
    } else {
      let next = issuePortLowerBound(events, firstCycle);
      while (events[next] <= lastVisible) {
        const x = Math.floor(Math.max(0, (events[next] - left) * cycleWidth));
        ctx.fillRect(x, y, 1, portRowHeight - 2);
        next = issuePortLowerBound(events, Math.floor(left + (x + 1) / cycleWidth));
        // The next cycle may overlap this pixel but begins in the following one.
        while (events[next] <= lastVisible && Math.floor(Math.max(0, (events[next] - left) * cycleWidth)) <= x) next++;
      }
    }
  }
  ctx.font = "10px system-ui";
  ctx.textBaseline = "middle";
  const step = issuePortTickStep(cycleWidth);
  for (let cycle = Math.ceil(Math.max(0, left) / step) * step; cycle <= lastVisible; cycle += step) {
    const x = (cycle - left) * cycleWidth;
    ctx.fillStyle = palette.text;
    ctx.fillText(cycle.toLocaleString(), x + 3, portRulerHeight / 2);
    ctx.fillStyle = palette.grid;
    ctx.globalAlpha = 0.24;
    ctx.fillRect(Math.round(x), portRulerHeight - 3, 1, height - portRulerHeight + 3);
    ctx.globalAlpha = 1;
  }
}

function drawIssuePortPanel(pipeline, metrics, redraw) {
  const viewer = pipeline?.closest(".viewer");
  if (!viewer) return;
  const labels = viewer.querySelector(".tessara-port-labels");
  const timeline = viewer.querySelector(".tessara-port-timeline");
  if (!labels || !timeline) return;
  const trace = metrics.trace;
  labels.hidden = timeline.hidden = !trace;
  if (!trace) {
    issuePortPanels.delete(viewer);
    return;
  }
  let panel = issuePortPanels.get(viewer);
  if (!panel || panel.labels !== labels) {
    panel = {labels, status: timeline.querySelector("output"), collapsed: false};
    issuePortPanels.set(viewer, panel);
  }
  const data = issuePortTraces.get(trace.stageLevelMap);
  const ports = issuePortRows(data);
  const {opWidth: cycleWidth} = metrics;
  const left = metrics.spec.position[0];
  const lastCycle = Math.floor(trace.lastCycle);
  const names = labels.querySelector(".tessara-port-names");
  const toggle = labels.querySelector("button");
  const canvas = timeline.querySelector("canvas");
  const collapsed = panel.collapsed || !ports.length;
  const chartHeight = portRulerHeight + ports.length * portRowHeight;
  viewer.style.setProperty("--issue-port-panel-height", `${26 + (collapsed ? 0 : chartHeight)}px`);
  toggle.disabled = !ports.length;
  toggle.textContent = collapsed ? "Issue ports ▸" : "Issue ports ▾";
  toggle.setAttribute("aria-expanded", String(!collapsed));
  names.hidden = canvas.hidden = collapsed;
  timeline.querySelector(".tessara-port-legend").hidden = !ports.length;
  const namesKey = ports.join(",");
  if (panel.namesKey !== namesKey) {
    names.replaceChildren(...ports.map(port => {
      const item = document.createElement("div");
      item.textContent = port;
      if (port === "M0") item.title = "Shared load and store-address port";
      return item;
    }));
    panel.namesKey = namesKey;
  }
  const width = pipeline.clientWidth;
  const first = Math.max(0, Math.floor(left));
  const last = Math.min(lastCycle, Math.ceil(left + width / cycleWidth) - 1);
  const range = !ports.length ? "No issue-port labels in this trace" :
    last < first ? "Outside trace" : `Cycles ${first.toLocaleString()}–${last.toLocaleString()}`;
  if (panel.trace !== trace) panel.hover = null;
  Object.assign(panel, {pipeline, metrics, trace, redraw: redraw ?? panel.redraw, range, ports, left,
    cycleWidth, lastCycle, activity: data?.activity});
  updateIssuePortStatus(panel);
  if (!collapsed && width > 0) {
    canvas.style.height = `${chartHeight}px`;
    paintIssuePorts(canvas, width, chartHeight, left, cycleWidth, lastCycle, ports, data.activity,
      metrics.spec.theme === "light");
  }
}
