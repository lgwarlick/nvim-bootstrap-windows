@echo off
rem The C compiler that tree-sitter-cli uses to build parsers: Zig (ADR-014). Install-TreeSitterParsers names this file
rem in CC. tree-sitter-cli passes the target x86_64-pc-windows-msvc, which Zig does not know, so it is replaced here
rem (COMPATIBILITY.md, known issue 6). Every other argument is passed on unchanged.
setlocal DisableDelayedExpansion
set arguments=%*
zig cc %arguments:x86_64-pc-windows-msvc=x86_64-windows-gnu%
