#!/usr/bin/env python3
"""Add the issue-port panel and forwarding arrows to Konata 1.2.0."""
import argparse
from pathlib import Path


STYLE = """
.viewer:not(.is-empty):has(> .tessara-port-labels:not([hidden])) {
    grid-template-rows: minmax(0, 1fr) var(--trace-navigator-effective-height, 0px) var(--issue-port-panel-height, 0px);
}
.viewer.is-trace-navigator-expanded:has(> .tessara-port-labels:not([hidden])) {
    --trace-navigator-effective-height: clamp(64px, var(--trace-navigator-height, 64px),
        max(64px, calc(100% - 96px - var(--issue-port-panel-height, 0px))));
}
.tessara-port-labels, .tessara-port-timeline {
    grid-row: 3;
    box-sizing: border-box;
    border-top: 1px solid #555b68;
    background: #262930;
    color: #e4eaf3;
    font: 11px system-ui, sans-serif;
    cursor: default;
}
.tessara-port-labels { grid-column: 1 / 3; background: #303340; }
.tessara-port-timeline { grid-column: 3; }
.tessara-port-labels[hidden], .tessara-port-timeline[hidden],
.tessara-port-names[hidden], .tessara-port-timeline [hidden] { display: none !important; }
.tessara-port-header, .tessara-port-toggle {
    box-sizing: border-box;
    height: 25px;
    padding: 0 8px;
}
.tessara-port-header { display: flex; gap: 12px; align-items: center; overflow: hidden; white-space: nowrap; }
.tessara-port-toggle {
    width: 100%;
    border: 0;
    background: transparent;
    color: inherit;
    text-align: left;
    font: 600 11px system-ui, sans-serif;
    cursor: pointer;
}
.tessara-port-toggle:disabled { cursor: default; }
.tessara-port-names { padding-top: 19px; }
.tessara-port-names > div {
    box-sizing: border-box;
    height: 17px;
    padding-left: 8px;
    line-height: 17px;
    font-family: ui-monospace, monospace;
}
.tessara-port-timeline canvas { display: block; width: 100%; cursor: crosshair; }
.tessara-port-legend { display: flex; gap: 12px; flex-shrink: 0; }
.tessara-port-legend > span::before {
    display: inline-block;
    width: 9px;
    height: 9px;
    margin-right: 4px;
    background: #353e4d;
    content: "";
}
.tessara-port-legend .tessara-port-active::before { background: #74b4ff; }
.tessara-port-status { min-width: 0; overflow: hidden; text-overflow: ellipsis; }
.theme-light .tessara-port-labels, .theme-light .tessara-port-timeline {
    border-top-color: #b7bcc5;
    background: #f4f4f4;
    color: #344256;
}
.theme-light .tessara-port-legend .tessara-port-active::before { background: #2067b2; }
.theme-light .tessara-port-legend .tessara-port-idle::before { background: #e3e8ee; }
"""


def replace_one(html, original, replacement, label):
    if html.count(original) != 1:
        raise ValueError(f"Expected one {label} hook in the Konata 1.2.0 bundle.")
    return html.replace(original, replacement, 1)


def add_panel(html, script):
    if "function drawIssuePortPanel(" in html:
        raise ValueError("This viewer already has the issue-port panel.")

    hooks = [
        (
            "class Xn{constructor(e=new Yt){",
            script + "\nclass Xn{constructor(e=new Yt){",
            "Kanata parser",
        ),
        (
            "else if(1===i)r.labelDetail+=o;else if(2===i)",
            "else if(1===i){r.labelDetail+=o;recordIssuePortLayout(this.stageLevelMap_,o)}else if(2===i)",
            "instruction detail",
        ),
        (
            "const c=new Ht;c.name=o,c.startCycle=this.currentCycle_,s.stages.push(c)",
            "recordIssuePortStart(this.stageLevelMap_,o,this.currentCycle_);"
            "const c=new Ht;c.name=o,c.startCycle=this.currentCycle_,s.stages.push(c)",
            "stage start",
        ),
        (
            "const m=We.current,g=k?.trace===m.trace?k.guide:null;",
            "const m=We.current,g=k?.trace===m.trace?k.guide:null;"
            "drawIssuePortPanel(u,m,()=>requestAnimationFrame(ot));",
            "pipeline redraw",
        ),
        (
            ')]}),Pe&&c.instructionVisible&&(0,r.jsx)("section",{id:"instruction-trace-navigator"',
            ')]}),(0,r.jsx)(issuePortLabels,{}),(0,r.jsx)(issuePortTimeline,{}),'
            'Pe&&c.instructionVisible&&(0,r.jsx)("section",{id:"instruction-trace-navigator"',
            "pipeline pane",
        ),
        (
            "if(void 0!==r&&-1!==r.consCycle)for(const h of r.prods){const f=this.metrics_.getOpFromID(h.opID);"
            "if(void 0===f||-1===f.prodCycle)continue;",
            "if(void 0!==r)for(const h of r.prods){const f=this.metrics_.getOpFromID(h.opID);"
            "if(void 0===f)continue;"
            "if(h.type===1){"
            "if(this.metrics_.spec.hideFlushedOps&&f.flush)continue;"
            "const storeM4=f.lanes.flatMap(lane=>lane?.stages??[])"
            ".filter(stage=>stage.name==='M4'&&stage.startCycle<=h.cycle)"
            ".reduce((latest,stage)=>Math.max(latest,stage.startCycle),f.fetchedCycle);"
            "const row=this.metrics_.spec.hideFlushedOps?f.rid:f.id;"
            "const from=[(storeM4-n)*this.metrics_.opWidth+o,(row-t+e)*this.metrics_.opHeight+s];"
            "const to=[(h.cycle-n)*this.metrics_.opWidth+a,(d-t+e)*this.metrics_.opHeight+s];"
            "i.strokeStyle=i.fillStyle='#00b4df';i.lineWidth=Math.max(u,2.5);"
            "this.drawArrow_(i,from,to,[to[0]-from[0],to[1]-from[1]],Math.max(u,2.5));"
            "i.strokeStyle=i.fillStyle=this.style_.pipelinePane.arrowColor;i.lineWidth=u;continue;"
            "}if(h.type===0&&f.prodCycle===-1&&r.consCycle!==-1){"
            "const loadM4=f.lanes.flatMap(lane=>lane?.stages??[])"
            ".filter(stage=>stage.name==='M4'&&stage.startCycle<=r.consCycle)"
            ".reduce((latest,stage)=>Math.max(latest,stage.startCycle),-1);"
            "if(loadM4!==-1&&!(this.metrics_.spec.hideFlushedOps&&f.flush)){"
            "const row=this.metrics_.spec.hideFlushedOps?f.rid:f.id;"
            "const from=[(loadM4-n)*this.metrics_.opWidth+a,(row-t+e)*this.metrics_.opHeight+s];"
            "const to=[(r.consCycle-n)*this.metrics_.opWidth+o,(d-t+e)*this.metrics_.opHeight+s];"
            "this.drawArrow_(i,from,to,[to[0]-from[0],to[1]-from[1]],u);"
            "}continue;}if(r.consCycle===-1||f.prodCycle===-1)continue;",
            "forwarding arrows",
        ),
        ("</head>", "<style>" + STYLE + "</style></head>", "document head"),
    ]
    for original, replacement, label in hooks:
        html = replace_one(html, original, replacement, label)
    return html


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("source", type=Path, help="Standalone Konata 1.2.0 HTML")
    parser.add_argument("output", type=Path, help="Path for the viewer with the issue-port panel")
    args = parser.parse_args()
    script = Path(__file__).with_name("konata_issue_ports.js").read_text(encoding="utf-8")
    try:
        html = add_panel(args.source.read_text(encoding="utf-8"), script)
    except ValueError as error:
        parser.error(str(error))
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(html, encoding="utf-8", newline="\n")


if __name__ == "__main__":
    main()
