import Foundation

// css for the reader page. themes and typefaces switch through data attributes on the root element so the
// script can change them live without reloading. radii come from one family: 8 for controls, 12 for cards.
nonisolated enum ReaderStylesheet {

    static let css: String = [tokenSheet(), baseSheet, templateSheet, motionSheet, accessibilitySheet].joined(separator: "\n")

    private struct Tokens {
        var scheme: String
        var bg: String
        var raised: String
        var fg: String
        var muted: String
        var faint: String
        var sep: String
        var fill: String
        var accent: String
        var mark: String
        var fade: String

        var declarations: String {
            "color-scheme:\(scheme);--bg:\(bg);--raised:\(raised);--fg:\(fg);--muted:\(muted);--faint:\(faint);"
                + "--sep:\(sep);--fill:\(fill);--accent:\(accent);--mark:\(mark);--fade:\(fade)"
        }
    }

    private static let light = Tokens(
        scheme: "light", bg: "#ffffff", raised: "#f5f5f7", fg: "#1d1d1f", muted: "#6e6e73", faint: "#86868b",
        sep: "rgba(60,60,67,.18)", fill: "rgba(120,120,128,.12)", accent: "#0066cc",
        mark: "rgba(120,120,128,.24)", fade: "rgba(0,0,0,.14)"
    )

    private static let sepia = Tokens(
        scheme: "light", bg: "#f4ecd8", raised: "#ece2c9", fg: "#3b2f20", muted: "#75624a", faint: "#8f7b60",
        sep: "rgba(59,47,32,.18)", fill: "rgba(59,47,32,.08)", accent: "#8a5a1f",
        mark: "rgba(59,47,32,.16)", fade: "rgba(59,47,32,.18)"
    )

    private static let dark = Tokens(
        scheme: "dark", bg: "#1c1c1e", raised: "#2c2c2e", fg: "#f5f5f7", muted: "#a1a1a6", faint: "#8e8e93",
        sep: "rgba(84,84,88,.6)", fill: "rgba(120,120,128,.24)", accent: "#2997ff",
        mark: "rgba(235,235,245,.18)", fade: "rgba(0,0,0,.55)"
    )

    private static func tokenSheet() -> String {
        var automatic = light
        automatic.scheme = "light dark"
        var darkAutomatic = dark
        darkAutomatic.scheme = "light dark"
        return """
        :root{\(light.declarations)}
        :root[data-theme="automatic"]{\(automatic.declarations)}
        :root[data-theme="light"]{\(light.declarations)}
        :root[data-theme="sepia"]{\(sepia.declarations)}
        :root[data-theme="dark"]{\(dark.declarations)}
        @media (prefers-color-scheme: dark){:root[data-theme="automatic"]{\(darkAutomatic.declarations)}}
        """
    }

    private static let baseSheet = #"""
    *,*::before,*::after{box-sizing:border-box}
    :root{
      --font-ui:-apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,sans-serif;
      --font-body:-apple-system,BlinkMacSystemFont,"SF Pro Text",system-ui,"Helvetica Neue",sans-serif;
      --font-mono:ui-monospace,"SF Mono",Menlo,Consolas,monospace;
      --font-size:19px;--gutter:clamp(20px,5vw,48px);--measure:62ch;--fs-small:max(13px,.85rem);
      --ease:cubic-bezier(.2,.8,.2,1);
      --inset-top:0px;--inset-right:0px;--inset-bottom:0px;--inset-left:0px;
    }
    :root[data-typeface="serif"]{--font-body:ui-serif,"New York","Iowan Old Style",Georgia,"Times New Roman",serif}
    :root[data-typeface="rounded"]{--font-body:ui-rounded,"SF Pro Rounded",-apple-system,system-ui,sans-serif}
    :root[data-typeface="monospaced"]{--font-body:ui-monospace,"SF Mono",Menlo,Consolas,monospace}
    :root[data-layout="compact"]{--gutter:20px}
    html{font-size:var(--font-size);-webkit-text-size-adjust:100%;text-size-adjust:100%;scroll-padding-top:calc(var(--inset-top) + 1rem)}
    body{
      margin:0;background:var(--bg);color:var(--fg);font-family:var(--font-body);font-size:1rem;line-height:1.58;
      -webkit-hyphens:auto;hyphens:auto;hanging-punctuation:first last;overflow-wrap:break-word;
      -webkit-font-smoothing:antialiased;
    }
    main{
      display:block;container-type:inline-size;
      padding:calc(var(--inset-top) + clamp(1rem,3vw,2.5rem)) calc(var(--inset-right) + var(--gutter)) calc(var(--inset-bottom) + 3rem) calc(var(--inset-left) + var(--gutter));
    }
    .page{max-width:var(--measure);margin:0 auto}
    .masthead,.prose{max-width:var(--measure);margin-inline:0}
    .masthead{margin-bottom:clamp(1.5rem,1rem + 2vw,2.5rem)}
    p{text-wrap:pretty}
    h1,h2,h3,h4,h5,h6{text-wrap:balance;-webkit-hyphens:manual;hyphens:manual}
    a{color:var(--accent)}
    a:not(.btn):not(.skip){
      text-decoration:underline;text-decoration-thickness:1px;text-underline-offset:.2em;
      text-decoration-color:color-mix(in srgb,currentColor 35%,transparent);
      background:linear-gradient(var(--fg),var(--fg)) 0 100%/0 1px no-repeat;
    }
    .sr-only{position:absolute!important;width:1px;height:1px;margin:-1px;padding:0;overflow:hidden;clip:rect(0 0 0 0);clip-path:inset(50%);white-space:nowrap;border:0}
    .skip{position:absolute;inset-inline-start:.75rem;top:-6rem;z-index:20;padding:.7rem 1.1rem;border-radius:8px;background:var(--fg);color:var(--bg);font:600 1rem var(--font-ui);text-decoration:none}
    .skip:focus{top:calc(var(--inset-top) + .6rem)}
    h1{margin:0 0 .7rem;font-size:clamp(2rem,1.4rem + 2.4vw,3rem);font-weight:700;line-height:1.1;letter-spacing:-.022em}
    .meta{display:flex;flex-wrap:wrap;gap:.2rem 1.1rem;margin:0 0 1.4rem;color:var(--muted);font:var(--fs-small)/1.4 var(--font-ui)}
    .meta-item{display:flex;margin:0}
    .meta dd{margin:0}
    .meta a{color:inherit}
    figure{margin:1.7rem 0}
    figure img{display:block;max-width:100%;height:auto;border-radius:12px;background:var(--fill)}
    figcaption{margin-top:.55rem;font:var(--fs-small)/1.45 var(--font-ui);color:var(--muted)}
    .masthead figure{margin:1.2rem 0 0}
    figure.lead img{width:100%;max-height:70vh;object-fit:cover}
    .prose>:first-child{margin-top:0}
    .prose p{margin:0 0 1.1em}
    .prose h2{margin:2em 0 .5em;font-size:1.5rem;line-height:1.2;font-weight:650;letter-spacing:-.012em}
    .prose h3{margin:1.8em 0 .45em;font-size:1.25rem;line-height:1.25;font-weight:650;letter-spacing:-.01em}
    .prose h4{margin:1.6em 0 .4em;font-size:1.1rem;font-weight:650}
    .prose h5,.prose h6{margin:1.5em 0 .4em;font-size:1rem;font-weight:650}
    .prose ul,.prose ol{margin:0 0 1.1em;padding-inline-start:1.5em}
    .prose li{margin:.35em 0}
    blockquote{margin:1.6em 0;padding-block:.1em;padding-inline:1.1em 0;border-inline-start:2px solid var(--fg);font-style:italic}
    blockquote p{margin:0}
    pre.code{margin:1.4em 0;padding:1rem 1.1rem;overflow-x:auto;background:var(--fill);border-radius:12px;font:max(13px,.84rem)/1.55 var(--font-mono);direction:ltr;text-align:left;white-space:pre;tab-size:4;-webkit-hyphens:none;hyphens:none}
    code{font-family:var(--font-mono);font-size:.88em;background:var(--fill);padding:.1em .3em;border-radius:4px;-webkit-hyphens:none;hyphens:none}
    pre.code code{background:none;padding:0;font-size:inherit}
    hr{width:100%;height:1px;margin:2.4rem 0;border:0;background:var(--sep)}
    .table-wrap{
      margin:1.5rem 0;overflow-x:auto;border-block:1px solid var(--sep);-webkit-overflow-scrolling:touch;
      background:
        linear-gradient(to right,var(--bg),var(--bg)) left center/2rem 100% no-repeat local,
        linear-gradient(to left,var(--bg),var(--bg)) right center/2rem 100% no-repeat local,
        linear-gradient(to right,var(--fade),transparent) left center/.9rem 100% no-repeat scroll,
        linear-gradient(to left,var(--fade),transparent) right center/.9rem 100% no-repeat scroll;
    }
    table{width:100%;border-collapse:collapse;font:var(--fs-small)/1.45 var(--font-ui);font-size:max(13px,.9rem);font-variant-numeric:tabular-nums;-webkit-hyphens:manual;hyphens:manual}
    th,td{padding:.65rem .85rem;text-align:start;vertical-align:top;border-bottom:1px solid var(--sep)}
    th{font-weight:600}
    thead th{border-bottom-color:var(--faint)}
    tbody tr:last-child td,tbody tr:last-child th{border-bottom:0}
    caption{padding:.7rem .85rem;text-align:start;font-weight:600;color:var(--muted)}
    .orbit-speaking{background:var(--mark);box-shadow:0 0 0 .3rem var(--mark);border-radius:8px;transition:background-color .2s}
    tr.orbit-speaking{box-shadow:none;border-radius:0}
    .orbit-active [data-speak-index]{cursor:pointer}
    .colophon{margin-top:3rem;padding-top:1rem;border-top:1px solid var(--sep);color:var(--muted);font:var(--fs-small)/1.4 var(--font-ui)}
    .empty{color:var(--muted)}
    summary{cursor:pointer;min-height:44px;list-style:none;display:flex;align-items:center;justify-content:space-between;gap:1rem}
    summary::-webkit-details-marker{display:none}
    summary::after{content:"+" / "";flex:none;font:500 1.3rem var(--font-ui);color:var(--muted)}
    details[open]>summary::after{content:"\2212" / ""}
    details.full-page{margin:2rem 0 0;border-top:1px solid var(--sep)}
    details.full-page>summary{justify-content:flex-start;font:600 1rem var(--font-ui)}
    details.full-page>summary::after{content:none}
    details.full-page>summary::before{content:"";flex:none;width:.5rem;height:.5rem;margin-inline:.2rem .3rem;border:solid var(--muted);border-width:0 2px 2px 0;transform:rotate(-45deg);transition:transform .15s var(--ease)}
    details.full-page[open]>summary::before{transform:rotate(45deg)}
    details.full-page>.prose{padding-top:.5rem}
    """#

    private static let templateSheet = #"""
    .tpl{margin:0 0 2.4rem}
    .tpl h2{margin:clamp(1.8rem,1.4rem + 1.5vw,2.6rem) 0 .5rem;font-size:1.3rem;font-weight:650;line-height:1.2;letter-spacing:-.01em;color:var(--fg)}
    .tpl h2.label{margin:0 0 .3rem;font:600 var(--fs-small)/1.3 var(--font-ui);letter-spacing:0;color:var(--muted)}
    .tpl h3{margin:1.4rem 0 .4rem;font-size:1.05rem;font-weight:650}
    .tpl>.provenance+h2,.tpl>h2:first-child{margin-top:0}
    .provenance{display:flex;align-items:center;gap:.4rem;margin:0 0 1.1rem;color:var(--muted);font:13px/1.4 var(--font-ui)}
    .provenance svg{flex:none;width:13px;height:13px;fill:currentColor}
    .provenance,.stats{max-width:var(--measure)}
    .tpl-title{max-width:calc(var(--measure) / 1.35);margin:0 0 .5rem;font-size:1.35rem;line-height:1.25;font-weight:650;letter-spacing:-.01em}
    .lead-summary{max-width:calc(var(--measure) / 1.2);margin:0 0 1.4rem;font-size:1.2rem;line-height:1.5}
    .stats{display:flex;flex-wrap:wrap;margin:0 0 1.6rem;padding:0;list-style:none}
    .stat{display:flex;flex-direction:column-reverse;margin:0;padding:.2rem 1.4rem}
    .stat:first-child{padding-inline-start:0}
    .stat+.stat{border-inline-start:1px solid var(--sep)}
    .stat-value{font:600 1.25rem/1.25 var(--font-ui);font-variant-numeric:tabular-nums}
    .stat-label{font:var(--fs-small)/1.3 var(--font-ui);color:var(--muted)}
    .split{display:block}
    .checklist,.steps{margin:0;padding:0;list-style:none}
    .checklist li{display:flex;align-items:flex-start;gap:.8rem;margin:0;border-bottom:1px solid var(--sep)}
    .checklist li:last-child{border-bottom:0}
    .check{-webkit-appearance:none;appearance:none;flex:none;display:grid;place-content:center;width:1.3rem;height:1.3rem;margin:.75rem 0 0;border:1.5px solid var(--faint);border-radius:8px;background:transparent;cursor:pointer}
    .check:checked{border-color:var(--fg);background:var(--fg)}
    .check:checked::after{content:"";width:.32rem;height:.66rem;margin-top:-.1rem;border:solid var(--bg);border-width:0 2px 2px 0;transform:rotate(45deg);animation:tick .16s var(--ease)}
    @keyframes tick{from{transform:rotate(45deg) scale(.7)}to{transform:rotate(45deg) scale(1)}}
    .checklist label{flex:1;min-width:0;padding:.7rem 0;cursor:pointer}
    .check:checked+label{color:var(--faint)}
    .qty{font-weight:650;font-variant-numeric:tabular-nums}
    .unit{font-weight:500}
    .note{color:var(--muted)}
    .steps{counter-reset:step}
    .steps>li{position:relative;display:grid;grid-template-columns:2.2rem minmax(0,1fr);column-gap:.4rem;margin:0;padding:.85rem 0;border-bottom:1px solid var(--sep);counter-increment:step}
    .steps>li:last-child{border-bottom:0}
    .steps>li::before{content:counter(step) / "";font:600 1rem/1.58 var(--font-ui);font-variant-numeric:tabular-nums;color:var(--muted)}
    .steps>li:has(.step-check:checked)::before{content:"\2713" / "";color:var(--fg)}
    .step-check{position:absolute;opacity:0;width:1px;height:1px;margin:0}
    .steps label{cursor:pointer}
    .step-check:checked+label{color:var(--faint)}
    .step-check:focus-visible+label{outline:2px solid var(--accent);outline-offset:4px;border-radius:4px}
    .step-body{min-width:0}
    .step-body h3{margin:0 0 .25rem;font-size:1.05rem}
    .step-body p{margin:0 0 .6rem}
    .scaler{display:flex;flex-wrap:wrap;align-items:center;gap:.4rem .9rem;margin:0 0 .8rem;font-family:var(--font-ui)}
    .scaler-label{color:var(--muted);font-size:var(--fs-small)}
    .scaler-value{min-width:2ch;font-size:1.25rem;font-weight:600;font-variant-numeric:tabular-nums}
    .stepper{display:inline-flex;border-radius:999px;background:var(--fill)}
    .scaler-btn{-webkit-appearance:none;appearance:none;min-width:max(2.2rem,36px);min-height:max(2.2rem,36px);padding:0 .5rem;border:0;background:transparent;color:var(--fg);font:500 1.3rem/1 var(--font-ui);cursor:pointer;touch-action:manipulation;transition:transform .12s var(--ease),background-color .12s var(--ease)}
    .scaler-btn:first-child{border-start-start-radius:999px;border-end-start-radius:999px}
    .scaler-btn:last-child{border-start-end-radius:999px;border-end-end-radius:999px;border-inline-start:1px solid var(--sep)}
    .scaler-btn[aria-disabled="true"]{opacity:.35;cursor:default}
    @media (pointer:coarse){.scaler-btn{min-width:44px;min-height:44px}}
    .callout{margin:1.2rem 0;padding:1rem 1.1rem;border-radius:12px;background:var(--fill)}
    .callout p{margin:0}
    .callout-label{margin:0 0 .3rem!important;font:600 var(--fs-small)/1.3 var(--font-ui);color:var(--muted)}
    .points{margin:0 0 1rem;padding-inline-start:1.3em}
    .points li{margin:.45rem 0}
    .points li::marker{color:var(--muted)}
    .verdict{margin:0 0 1rem;font-size:1.35rem;line-height:1.4;font-weight:600;text-wrap:balance}
    .rating-row{margin:0 0 1.2rem}
    .rating{display:inline-flex;align-items:center;gap:.6rem}
    .stars{position:relative;display:inline-block;font-size:1.3rem;line-height:1;letter-spacing:.06em;white-space:nowrap}
    .stars::before{content:"\2605\2605\2605\2605\2605" / "";color:var(--sep)}
    .stars::after{content:"\2605\2605\2605\2605\2605" / "";position:absolute;inset-block:0;inset-inline-start:0;width:var(--pct);overflow:hidden;color:var(--fg)}
    .rating-text{font:600 1.25rem var(--font-ui);font-variant-numeric:tabular-nums}
    .proscons{display:grid;grid-template-columns:1fr;gap:1.2rem 2.5rem;margin:0 0 1rem}
    @container (min-width:34rem){.proscons:not(.single){grid-template-columns:1fr 1fr}}
    .pc{padding-top:.2rem;border-top:1px solid var(--sep)}
    .tpl .pc h3{margin:.7rem 0 .5rem;font-size:1.05rem}
    .pc ul{margin:0;padding:0;list-style:none}
    .pc li{position:relative;margin:.45rem 0;padding-inline-start:1.4rem}
    .pc li::before{position:absolute;inset-inline-start:0;font-weight:600}
    .pros li::before{content:"+" / ""}
    .cons li::before{content:"\2212" / ""}
    .facts{margin:0 0 1.3rem}
    .fact{display:grid;grid-template-columns:8rem 1fr;gap:.2rem 1rem;padding:.8rem 0;border-bottom:1px solid var(--sep)}
    @container (max-width:30rem){.fact{grid-template-columns:1fr}}
    .fact dt{color:var(--muted);font:var(--fs-small)/1.6 var(--font-ui)}
    .fact dd{margin:0;font-weight:500}
    .btn{display:inline-flex;align-items:center;justify-content:center;min-height:44px;padding:.65rem 1.3rem;border-radius:8px;background:var(--fg);color:var(--bg);font:600 1rem/1 var(--font-ui);text-decoration:none;transition:transform .12s var(--ease),opacity .12s var(--ease)}
    .question{margin:0 0 1rem;font-size:1.3rem;line-height:1.35;font-weight:650;letter-spacing:-.01em}
    .answer-card{margin:0 0 .8rem;padding:1rem 1.1rem;border-radius:12px;background:var(--fill)}
    .tpl .answer-card h3{margin:0 0 .35rem;font-size:1rem}
    .answer-card.accepted h3::before{content:"\2713\00a0" / ""}
    .answer-card p{margin:0}
    .answer-meta{margin-top:.5rem!important;color:var(--muted);font:var(--fs-small)/1.4 var(--font-ui)}
    details.faq{border-bottom:1px solid var(--sep)}
    details.faq>summary{padding:.6rem 0;font-weight:600}
    details.faq>p{margin:0 0 1rem}
    .toc ol{margin:0;padding-inline-start:1.4rem}
    .toc li{margin:.4rem 0}
    @container (min-width:760px) and (min-width:40rem){
      body[data-split] .page{max-width:68rem}
      .split{display:grid;grid-template-columns:minmax(0,2fr) minmax(0,3fr);gap:0 clamp(1.5rem,4cqi,3rem);align-items:start}
      .split>.side{min-width:0;position:sticky;top:calc(var(--inset-top) + 1rem);max-height:calc(100vh - var(--inset-top) - var(--inset-bottom) - 2rem);overflow:auto;padding-block:.4rem;padding-inline:.4rem .5rem;margin-block-start:-.4rem;margin-inline-start:-.4rem}
      .side>h2:first-child,.main-col>h2:first-child{margin-top:0}
    }
    @container (max-width:30rem){
      .stats{display:grid;grid-template-columns:1fr 1fr;gap:1rem 0}
      .stat{padding:0 0 0 1rem}
      .stat:nth-child(odd){padding-inline-start:0;border-inline-start:0}
    }
    """#

    private static let motionSheet = #"""
    @media (hover:hover) and (pointer:fine){
      a:not(.btn):not(.skip){transition:background-size .15s var(--ease)}
      a:not(.btn):not(.skip):hover{background-size:100% 1px}
      .scaler-btn:not([aria-disabled="true"]):hover{transform:translateY(-1px);background:color-mix(in srgb,var(--fill),var(--fg) 14%);transition-duration:.15s}
      .scaler-btn:not([aria-disabled="true"]):active{transform:translateY(1px) scale(.985);transition-duration:.09s}
      .btn:hover{transform:translateY(-1px);opacity:.86;transition-duration:.15s}
      .btn:active{transform:translateY(1px) scale(.985);transition-duration:.09s}
    }
    """#

    private static let accessibilitySheet = #"""
    :focus-visible{outline:2px solid var(--accent);outline-offset:3px;border-radius:4px}
    [tabindex="-1"]:focus{outline:none}
    @media (prefers-reduced-motion: reduce){
      *,*::before,*::after{transition:none!important;animation:none!important;scroll-behavior:auto!important}
    }
    @media (prefers-contrast: more){
      :root[data-theme]{--sep:var(--fg);--muted:var(--fg);--faint:var(--fg)}
      a:not(.btn):not(.skip){text-decoration-thickness:2px;text-decoration-color:currentColor}
      .orbit-speaking{outline:3px solid var(--fg);outline-offset:2px;box-shadow:none}
      .check{border-width:2px}
      .stars::before{color:var(--faint);opacity:.4}
      :focus-visible{outline-width:3px}
    }
    """#
}
