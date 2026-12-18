package io.github.branded4lifee.kotormodmanager;

import android.os.ParcelFileDescriptor;

// Runs inside a Shizuku user service (shell or root uid), so it can reach
// other apps' Android/data folders. Every call returns a JSON object with
// "ok": true/false and "error" when it failed.
interface IFileService {
    // Called by the Shizuku server to stop the service. The id is fixed by Shizuku.
    void destroy() = 16777114;

    int uid() = 1;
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
    // Writes one zip entry into the descriptor the app passes.
    String zipExtract(String zip, String entry, in ParcelFileDescriptor dest) = 12;

    // Lists write their entries as a JSON array into the descriptor the app
    // passes, because a long list (a big override folder, the OBB's zip
    // index) doesn't fit in one binder reply. The reply holds only "ok".
    String listTo(String path, in ParcelFileDescriptor dest) = 13;
    String zipListTo(String path, in ParcelFileDescriptor dest) = 14;

    // Part of a big file (the end of the main OBB) into the descriptor.
    String readRange(String path, long offset, long length, in ParcelFileDescriptor dest) = 15;
    // Writes what the descriptor holds over the file's bytes from [offset],
    // never changing the file's size. Used to change the main OBB, which the
    // game checks by size, without copying the whole file.
    String writeRange(String path, long offset, in ParcelFileDescriptor src) = 16;
}
