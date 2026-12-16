# winget manifest (prepared, NOT published)

`ValonHajredini.SuperExplorer.*.yaml` are a manifest set for the Windows Package Manager Community Repository, in the multi-file
format (manifest schema 1.6). **Nothing here has been submitted or uploaded**, and the installer URL and SHA-256 are placeholders
until a release exists. Publishing is a separate step the owner confirms.

To fill one in after a release is uploaded: put the real `InstallerUrl`, run
`.\installer\Prepare-Winget.ps1 -InstallerPath <the setup exe> -InstallerUrl <its public URL>` (it rewrites the version, the
hash and the URL in copies under `installer\out\winget`), validate with `winget validate <folder>`, then submit the folder as a pull
request to `microsoft/winget-pkgs` yourself.
