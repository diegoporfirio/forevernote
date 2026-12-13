# Backup to a folder (no OAuth)

This is the simplest way to keep an encrypted copy of your notes in Google
Drive without configuring an OAuth client. The app writes a sealed `.fnec`
snapshot to a folder you choose; the Google Drive desktop client (or OneDrive,
Dropbox, etc.) syncs that file.

## On the Mac

1. Install **Google Drive for desktop** and sign in.
2. In ForeverNote, open **Backup → Backup em arquivo**.
3. Tap **Pasta de backup** and choose the synced folder, for example
   `Google Drive/My Drive/ForeverNote`.
4. Tap **Salvar backup na pasta** to write a timestamped `.fnec`.
5. Optionally enable **Backup automático na pasta**. While the app is open, it
   writes at most one snapshot per day to that folder.

The file is encrypted with AES-256-GCM before it is written. Google Drive only
sees ciphertext.

## On the Samsung

The file is a **snapshot**, not a live sync:

1. Open the Google Drive app on the phone and download the latest `.fnec` to
   the device (Downloads).
2. In ForeverNote, open **Backup → Restaurar de arquivo** and select the
   downloaded `.fnec`.
3. Enter the vault password or recovery key.

Android's system file picker does not always expose Google Drive directly, so
downloading the file first is the reliable path. For automatic multi-device
merge and conflict handling, use the integrated Google Drive sync (OAuth)
instead.

## macOS sandbox note

The macOS build is sandboxed. The folder permission is granted for the app
session; after restarting the app, you may need to choose the folder again. If
the automatic backup fails silently, open the backup screen and tap
**Salvar backup na pasta** to re-grant access and see the error.
