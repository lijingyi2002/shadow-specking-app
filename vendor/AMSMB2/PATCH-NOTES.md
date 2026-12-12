# Vendored AMSMB2 (Phase 0)

Source: https://github.com/amosavian/AMSMB2 (4.0.3) + libsmb2 submodule.
License: AMSMB2 MIT, libsmb2 LGPL-2.1 (see LICENSE / Dependencies/libsmb2/LICENCE-LGPL-2.1.txt).

Local modifications for Phase 0:
- Product changed from dynamic to static library, so the app can be signed directly without an embedded framework.
- Removed remote swift-system / swift-atomics dependencies and the test target; on Darwin AMSMB2 imports the system `System` module instead.
- libsmb2 submodule checked in (no nested .git).

Before shipping, decide whether to restore upstream package resolution or keep this patched local package with license compliance review.
