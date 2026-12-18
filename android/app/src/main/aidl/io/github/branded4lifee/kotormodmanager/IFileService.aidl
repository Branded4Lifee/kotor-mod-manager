package io.github.branded4lifee.kotormodmanager;

import android.os.ParcelFileDescriptor;

// Runs inside a Shizuku user service (shell or root uid), so it can reach
// other apps' Android/data folders. Every call returns a JSON object with
// "ok": true/false and "error" when it failed.
interface IFileService {
    // Called by the Shizuku server to stop the service. The id is fixed by Shizuku.
    void destroy() = 16777114;

    int uid() = 1;
    String list(String path) = 2;
    String stat(String path) = 3;
    String mkdirs(String path) = 4;
    String writeText(String path, String text) = 5;
    String readText(String path) = 6;
    String delete(String path) = 7;

    // Copies between the app's own storage and any path the service can
    // reach. The app opens its file and passes the descriptor, because the
    // service can't open the app's private files itself.
    String copyIn(String dest, in ParcelFileDescriptor src) = 8;
    String copyOut(String src, in ParcelFileDescriptor dest) = 9;

    // First bytes of a file as hex, to tell what kind of file it is.
    String head(String path, int count) = 10;
    // Entries of a zip file (the game's OBB may be one): name, size.
    String zipList(String path) = 11;
    // Writes one zip entry into the descriptor the app passes.
    String zipExtract(String zip, String entry, in ParcelFileDescriptor dest) = 12;
}
