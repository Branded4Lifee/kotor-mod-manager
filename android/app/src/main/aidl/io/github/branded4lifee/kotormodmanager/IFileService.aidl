package io.github.branded4lifee.kotormodmanager;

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
}
