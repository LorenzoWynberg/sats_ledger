defmodule SatsLedgerWeb.Layouts do
  @moduledoc """
  The HTML shell around the live ledger page. The page's content is the
  LiveView's own render; this only adds the head and the two scripts.
  """
  use SatsLedgerWeb, :html

  @doc """
  The root layout. The script opens the LiveView websocket, sending the
  wallet's session token from this browser's localStorage (the same one the
  wallet at `/` uses), so the server can tell whether this is an admin.
  """
  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={get_csrf_token()} />
        <title>Ledger, live · sats ledger</title>
        <link
          rel="icon"
          href="data:image/svg+xml,<svg xmlns=%22http://www.w3.org/2000/svg%22 viewBox=%220 0 32 32%22><circle cx=%2216%22 cy=%2216%22 r=%2216%22 fill=%22%23e8890c%22/></svg>"
        />
        <link rel="preconnect" href="https://fonts.googleapis.com" />
        <link rel="preconnect" href="https://fonts.gstatic.com" crossorigin />
        <link
          href="https://fonts.googleapis.com/css2?family=Schibsted+Grotesk:wght@400;500;600;700;800&display=swap"
          rel="stylesheet"
        />
        <style>
          :root {
            --paper: #edf0f3; --surface: #fff; --ink: #16213a; --muted: #5b6478; --line: #d5dae1;
            --sat: #e8890c; --in: #187a52; --out: #b23a2a;
            --font: "Schibsted Grotesk", system-ui, sans-serif;
          }
          * { box-sizing: border-box; }
          body { margin: 0; background: var(--paper); color: var(--ink); font: 16px/1.5 var(--font); }
          .wrap { max-width: 900px; margin: 0 auto; padding: 24px 20px 64px; }
          .top { display: flex; align-items: baseline; justify-content: space-between; gap: 16px; }
          .brand { font-size: 22px; font-weight: 800; letter-spacing: -0.02em; margin: 0; }
          .brand small { font-weight: 500; color: var(--muted); font-size: 15px; margin-left: 8px; }
          a { color: var(--ink); font-weight: 600; text-underline-offset: 3px; }
          .check { margin: 32px 0 24px; }
          .check .sum { font-size: clamp(40px, 8vw, 64px); font-weight: 800; letter-spacing: -0.04em; line-height: 1; margin: 0; }
          .check .sum small { font-size: .4em; color: var(--sat); margin-left: 6px; letter-spacing: 0; }
          .check p { margin: 8px 0 0; color: var(--muted); }
          .ok { color: var(--in); font-weight: 600; }
          .broken { color: var(--out); font-weight: 700; }
          .live-dot { display: inline-block; width: 9px; height: 9px; border-radius: 50%; background: var(--in); margin-right: 6px; }
          .grid { display: grid; grid-template-columns: minmax(0, 1fr) minmax(0, 1fr); gap: 16px; }
          @media (max-width: 640px) { .grid { grid-template-columns: 1fr; } }
          .card { background: var(--surface); border: 1px solid var(--line); border-radius: 14px; padding: 18px 20px; }
          h2 { font-size: 18px; margin: 0 0 10px; }
          ul { list-style: none; margin: 0; padding: 0; }
          li { display: flex; justify-content: space-between; gap: 12px; padding: 8px 0; border-top: 1px solid var(--line); }
          li:first-child { border-top: 0; }
          .who small { display: block; color: var(--muted); font-size: 13px; }
          .num { font-variant-numeric: tabular-nums; font-weight: 700; white-space: nowrap; }
          .neg { color: var(--out); }
          .empty { color: var(--muted); }
          .flash { animation: flash 1.6s ease-out; }
          @keyframes flash { from { background: #fdebc8; } to { background: transparent; } }
          @media (prefers-reduced-motion: reduce) { .flash { animation: none; } }
          .notice { margin-top: 48px; }
          .card-head { display: flex; justify-content: space-between; align-items: baseline; gap: 12px; }
          .card-head a { font-size: 14px; }
          .filters { display: flex; gap: 8px; margin: 0 0 10px; }
          .filters input, .filters select {
            flex: 1; min-width: 0; font: inherit; font-size: 15px; color: var(--ink);
            background: var(--surface); border: 1px solid var(--line); border-radius: 8px; padding: 6px 9px;
          }
          .filters :focus-visible, .row-link:focus-visible { outline: 3px solid var(--sat); outline-offset: 1px; }
          li:has(.row-link) { padding: 0; }
          .row-link {
            display: flex; justify-content: space-between; gap: 12px; width: 100%;
            padding: 8px 8px; margin: 0 -8px; box-sizing: content-box;
            color: inherit; font-weight: inherit; text-decoration: none; border-radius: 8px;
          }
          .row-link:hover { background: var(--paper); }
          li.selected .row-link { background: #f8ecd6; }
          .lightning { margin-top: 16px; }
          .lightning .card-head p { margin: 0; color: var(--muted); }
          .paid { display: flex; align-items: baseline; gap: 10px; white-space: nowrap; }
          .paid small { color: var(--muted); font-size: 13px; }
          .badge { font-size: 12px; font-weight: 700; padding: 2px 8px; border-radius: 999px; background: var(--paper); color: var(--muted); }
          .badge.succeeded { background: #dcefe6; color: var(--in); }
          .badge.failed { background: #f6dedb; color: var(--out); }
          .badge.pending, .badge.reserving { background: #fdebc8; color: #8a4f00; }
        </style>
        <script defer src="/vendor/phoenix.min.js"></script>
        <script defer src="/vendor/phoenix_live_view.min.js"></script>
        <script type="module">
          // The same lock as the wallet's: a locked wallet (a hard reload,
          // 15 idle minutes, Lock) sends the person to unlock, then back here.
          import * as unlock from "/assets/unlock.js";
          if (!unlock.isUnlocked()) {
            unlock.sendToUnlock();
          } else {
            unlock.watchIdle(() => unlock.sendToUnlock());

            const csrf = document.querySelector("meta[name='csrf-token']").content;
            const token = localStorage.getItem("sats.session");
            const liveSocket = new LiveView.LiveSocket("/live", Phoenix.Socket, {
              params: { _csrf_token: csrf, token }
            });
            liveSocket.connect();
          }
        </script>
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end
end
