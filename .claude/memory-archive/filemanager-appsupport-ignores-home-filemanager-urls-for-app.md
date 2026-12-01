# Archived by librarian pass, 2026-12-01: duplicate of
# `filemanager-app-support-ignores-home-and-url-applicationsupp` (kept, cleaner
# text). Also heals one wiki-grouping split.

filemanager-appsupport-ignores-home: FileManager.urls(for:.applicationSupportDirectory) ignores $HOME, and URL.applicationSupport hardcodes the shipped bundle id — so swift-test processes read the user's REAL support files, and $HOME-based test profiles are void
