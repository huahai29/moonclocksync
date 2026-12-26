///|
let joint_css : String =
  #|article{margin-top:18px}section{padding:17px 22px}section+section,details+section{border-top:1px solid #e4ecef}
  #|.line,.fault{display:grid;grid-template-columns:1fr 1.15fr 1.6fr 1.35fr;gap:16px;align-items:center}
  #|.line small,.fault small{margin:0 0 2px}.line>*,.fault>*{min-width:0}.line .pill{display:inline-block;margin-left:4px}
  #|.meter{height:5px;background:#edf1f3;border-radius:5px;margin-top:5px}.meter i{display:block;border-radius:5px;background:var(--fg);height:100%}
  #|.fault{grid-template-columns:1fr 1.5fr 1fr}.fault b{color:#92410f}.fault small{margin:3px 0 0}
  #|.trace{margin:0;display:flex;flex-wrap:wrap;align-items:center;gap:8px;list-style:none;padding:12px 0}.trace li{display:flex;gap:6px;align-items:center;flex-wrap:wrap;max-width:100%}
  #|.trace li:not(:last-child)::after{content:"→";color:#627e8b}.trace small{margin:0}.trace strong{padding:2px 6px;border-radius:4px;background:#ecf8f4;overflow-wrap:anywhere;max-width:100%}
  #|summary{display:flex;justify-content:space-between;color:#183c50;font-weight:600;gap:8px}.title{flex-wrap:wrap}
  #|@media(max-width:720px){.line{grid-template-columns:1fr 1fr;gap:10px}.fault{grid-template-columns:minmax(0,1fr);gap:6px}section{padding:14px}.stats b{font-size:17px}.line .pill{margin-left:0}header{font-size:16px}}

///|
let demo_css : String =
  #|.route{display:flex;align-items:center;justify-content:center;padding:22px 24px;gap:18px}.node{display:grid;grid-template-columns:auto auto;column-gap:11px;align-items:center}.node b{color:#17384b;font-size:16px}.node small{margin:0}
  #|.node svg{grid-row:1/3;stroke:#097565;fill:none;stroke-width:1.7;stroke-linecap:round;stroke-linejoin:round;background:#e5f5f1;padding:8px;width:40px;height:40px;border-radius:11px}
  #|.link{display:flex;align-items:center;gap:8px;flex:1;color:#546e7b;font:13px Consolas,monospace}.link::before,.link::after{content:"";height:1px;background:#a5bec7;flex:1}
  #|.review-head{display:flex;justify-content:space-between;align-items:center;gap:7px;flex-wrap:wrap;margin:25px 0 12px}.review-head h2{font-size:19px}
  #|.choice{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:16px;position:relative}
  #|.choice input{position:absolute;opacity:0;width:1px;height:1px}.choice label{display:block;cursor:pointer;background:white;padding:18px 21px;border-radius:12px;box-shadow:inset 0 0 0 1px #d8e1e7;overflow-wrap:anywhere}
  #|.choice input:checked+label{box-shadow:inset 0 0 0 2px var(--fg);background:linear-gradient(135deg,var(--bg),white 76%)}.choice label:hover{box-shadow:inset 0 0 0 1px var(--fg)}.choice input:focus-visible+label{outline:3px solid #2375bc;outline-offset:4px}
  #|.stage{display:flex;align-items:center;gap:8px;flex-wrap:wrap;font-weight:600}.stage .pill{margin-left:auto}.stage::before{content:"";box-sizing:border-box;width:15px;height:15px;border-radius:50%;box-shadow:inset 0 0 0 1px #91a1ac;background:white}
  #|.choice input:checked+label .stage::before{box-shadow:inset 0 0 0 4px var(--fg)}
  #|.reading{display:block;margin:10px 0 4px;font:600 28px/1.2 "Segoe UI",sans-serif;letter-spacing:-.5px}.caption{color:#465e71;font-size:14px}
  #|.context{grid-column:1/-1;display:none}.context article{margin-top:0}.context>p{margin:0 0 14px;padding:0 4px;color:#354f60;overflow-wrap:anywhere}
  #|#raw:checked~#raw-view,#checked:checked~#checked-view{display:block}
  #|.commands pre{white-space:pre-wrap;overflow-wrap:anywhere;padding:13px;border-radius:7px;margin:7px 0 18px;background:#eef3f6;font:13px/1.6 Consolas,monospace;color:#19364b}.commands pre:last-child{margin-bottom:2px}
  #|@media(max-width:650px){.route{padding:15px 10px;gap:4px}.node{display:flex;flex-direction:column;gap:2px}.node b{font-size:14px}.link{font-size:12px;gap:2px}.link::after,.link::before{min-width:3px}.choice{gap:9px}.choice label{padding:12px}.stage{font-size:14px;gap:6px}.stage .pill{margin:0}.reading{font-size:23px}.caption{font-size:13px}.context>p{font-size:14px;margin:6px 0 10px}}
  #|@media(max-width:350px){.route{flex-wrap:wrap}.link{flex:none}.link::before,.link::after{display:none}.node svg{width:33px;height:33px;padding:6px}}
  #|@media print{.context,details>*{display:block}.choice label{break-inside:avoid}}
