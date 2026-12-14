# callas pdfToolbox — install and licence steps for Loupe

Loupe never installs or activates pdfToolbox for you. These are the official steps, written so they can be copied into Terminal where needed. Nothing in this file is executed automatically.

Official guides:

- Installation and activation of pdfToolbox Server/CLI:  
  https://help.callassoftware.com/m/pdftoolbox/l/657637-installation-and-activation-of-pdftoolbox-server-cli
- Installation on Mac:  
  https://help.callassoftware.com/a/681577-installation-of-pdftoolbox-desktop-or-server-on-mac
- Licence server (on-premise) — this is what Loupe uses by default:  
  https://help.callassoftware.com/m/licenseserver/l/921378-using-the-license-server-on-premise
- Using a licence from the licence server (flag syntax):  
  https://help.callassoftware.com/m/licenseserver/l/1113917-using-a-license-from-the-license-server
- Licence server (SaaS, Wallet ID — not required here):  
  https://help.callassoftware.com/m/pdftoolbox/l/1599413-using-the-license-server
- Version history:  
  https://callassoftware.com/version-history/

## Licensing on this Mac (default)

If your site runs an **on-prem licence server**, configure it here. Loupe’s Callas settings default to:

- Engine: **Licence server**
- Host: `licence-server.example.com:1401`
- Wallet ID: **left blank** (optional; only used for callas SaaS)
- No callas web account is needed for licensing

Status page (Loupe’s **Test licence server** button does a harmless HTTP GET of this; it does not check out a licence):

```
http://licence-server.example.com:1401/status/index.html
```

The official CLI flag, documented for pdfToolbox 10.2 through current 17.x, is:

```
--licenseserver=licence-server.example.com:1401
```

If the installed CLI’s `--help` documents the split form `--licenseserver --servers=host:port` instead, Loupe detects that via `--version` / `--help` and uses it. `--lsmessage=` (Wallet ID) is omitted unless you fill it in.

## 1. Install the CLI

A callas web account is not required for licensing on this Mac. You only need the pdfToolbox command-line tool installed (Server or Desktop both include it). A new major version should be installed into a **new folder**, not on top of an older major version (callas’s own note).

After install, the CLI is typically at one of:

```
/Applications/callas pdfToolbox 17/cli/pdfToolbox
/Applications/callas pdfToolbox Server 17/cli/pdfToolbox
/Applications/callas pdfToolbox CLI 17/pdfToolbox
/usr/local/bin/pdfToolbox
```

The exact folder name includes the product and version. Loupe’s **Auto-detect** searches every `/Applications/callas pdfToolbox*` folder for an executable named `pdfToolbox` (preferring `cli/pdfToolbox` and the newest version). If it cannot find it, use **Choose CLI…** in the Callas tab and pick the `pdfToolbox` binary.

Quick check in Terminal:

```sh
pdfToolbox --version
pdfToolbox --help
```

Look in `--help` for `--licenseserver`. The documented syntax should be `--licenseserver=<IP Address>:<PORT>`.

## 2. Point Loupe at the CLI

1. Open a PDF in Loupe and go to the **Callas** inspector tab.
2. Click **Auto-detect**, or **Choose CLI…** and select the `pdfToolbox` binary.
3. Confirm Engine is **Licence server** and the host is `licence-server.example.com:1401`. Leave the Wallet ID blank.
4. Click **Test licence server** to reach the status page. If the CLI is not installed yet, the test still checks the server and says so clearly.
5. Add profile folders (or drop `.kfpx` files). Loupe reads them; it does not modify the originals.
6. Run a profile. Results land in a new folder next to the PDF (or the folder you set). The original PDF is never overwritten.

## 3. Optional: local activation instead of the licence server

Only if you want to use a licence key or trial on this Mac, rather than the on-prem server. Set **Engine: Local CLI** in Loupe afterwards.

From the install folder:

```sh
# Full licence (key is on License.pdf / the registration mail):
pdfToolbox --keycode "<name>" "<company>" <licenseCode>

# Or a 14-day trial:
pdfToolbox --keycode "<name>" "<company>" trial
```

The command prints text that must be e-mailed to the address it names. Save the activation file from the reply (it is only valid for **48 hours**), then:

```sh
pdfToolbox --activate <path to activation file>
```

### callas SaaS licence server

If you ever point Loupe at the callas SaaS server instead of the on-prem one, use host `licenseserver.callassoftware.com` and a **Wallet ID** (`--lsmessage=`). Outbound TCP port 1400 must be reachable. A developer cartridge also needs `--lsdev`. This is not required for the Default on-prem server.

## What Loupe will not do

- It will not download or run the callas installer.
- It will not call `--keycode` or `--activate` for you.
- It will not overwrite the input PDF (processed files get a unique name such as `name.callas.pdf`).
