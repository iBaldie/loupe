# Loupe 1.1.0: release source

This tree is the source of the Loupe 1.1.0 release (14 December 2026), published as the corresponding
source under the GNU Affero General Public License v3.0 or later (AGPL-3.0-or-later).

Copyright (c) 2026 Liam Baldwin. Licensed under AGPL-3.0-or-later: see LICENSE.
The "All rights reserved" wording in this snapshot's README, Info.plist and About box is what the
1.1.0 build shipped with; it is superseded by the AGPL-3.0-or-later licence, and later versions
carry the corrected notices (see the main branch, THIRD-PARTY-NOTICES).

Changes from the private development tree (none of them affect the app that is built):
- Customer and partner material was removed from the tests: a customer business-card PDF is
  replaced by a synthetic card file (tests/make_cards.py, ground truth regenerated with
  tests/groundtruth.py); a partner's pdfToolbox process plan and its run report are replaced by a fully
  generated neutral plan and report (tests/make_plan_fixture.py); generated test output (tests/output) and app screenshots
  (shots/) are not included.
- The callas licence-server default host was replaced with the placeholder
  licence-server.example.com (set your own server in Loupe's Callas settings).
- Internal machine paths were removed from scripts and docs; scripts/sync-to-mac.sh is not included.

Third-party libraries (MuPDF and jbig2dec are AGPL-3.0-or-later): see LICENSES.md here and
THIRD-PARTY-NOTICES on the main branch. Source: https://github.com/iBaldie/loupe
