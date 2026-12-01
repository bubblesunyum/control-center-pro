# Archived by librarian pass, 2026-12-01: false, superseded by
# `app-sh-launch-minus-600-fixed`. scripts/app.sh passes --args only when
# non-empty and retries 3x (ccp-qahu); bare --launch works.

bare scripts/app.sh --launch passes empty --args to open and fails with -600, leaving the stale app running — always relaunch with an app flag like --show-panel
