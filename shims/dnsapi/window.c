/*
 * Reapply PreForm's saved window geometry.
 *
 * PreForm saves the main window's client geometry under
 * HKCU\Software\Formlabs\<app>\UI.MainWindowRegistry on every move and resize, and restores it
 * when the window is shown. Its save handlers already run while the window is created and its
 * menu bar attached, so before the restore they replace x, y and height with the default
 * 700x500 centered geometry. Only the width comes back. A maximized window is restored
 * correctly, so only a windowed geometry is applied here.
 *
 * In PreForm.exe a thread reads the saved values at load, before the window exists, and
 * applies them when the main window (the top-level window with a menu bar) is first shown.
 * SetWindowPos on another thread's window runs on that window's thread, after PreForm's own
 * restore.
 */
#include <windows.h>

#define VISIBILITY_WINDOWED 2 /* QWindow::Windowed */

static struct { int x, y, width, height; } saved;
static HWINEVENTHOOK hook;

static int read_int(HKEY key, const WCHAR *name, int *out)
{
    DWORD value, size = sizeof(value);
    if (RegGetValueW(key, NULL, name, RRF_RT_REG_DWORD, NULL, &value, &size)) return 0;
    *out = (int)value;
    return 1;
}

/* The key is under the application name, so look in every Formlabs\<app> key */
static int read_saved(void)
{
    HKEY formlabs, key;
    WCHAR path[300];
    DWORD len;
    int visibility, ok = 0;

    if (RegOpenKeyExW(HKEY_CURRENT_USER, L"Software\\Formlabs", 0, KEY_READ, &formlabs)) return 0;
    for (DWORD i = 0; !ok && (len = 256, !RegEnumKeyExW(formlabs, i, path, &len, NULL, NULL, NULL, NULL)); i++) {
        lstrcatW(path, L"\\UI.MainWindowRegistry");
        if (RegOpenKeyExW(formlabs, path, 0, KEY_READ, &key)) continue;
        ok = read_int(key, L"visibility", &visibility) && visibility == VISIBILITY_WINDOWED
            && read_int(key, L"x", &saved.x) && read_int(key, L"y", &saved.y)
            && read_int(key, L"width", &saved.width) && read_int(key, L"height", &saved.height)
            && saved.width > 0 && saved.height > 0;
        RegCloseKey(key);
    }
    RegCloseKey(formlabs);
    return ok;
}

static void apply(HWND hwnd)
{
    UINT dpi = GetDpiForWindow(hwnd);
    RECT win, client, target;
    POINT origin = { 0, 0 };

    /* Qt saves device-independent pixels */
    target.left = MulDiv(saved.x, dpi, 96);
    target.top = MulDiv(saved.y, dpi, 96);
    target.right = target.left + MulDiv(saved.width, dpi, 96);
    target.bottom = target.top + MulDiv(saved.height, dpi, 96);
    if (!MonitorFromRect(&target, MONITOR_DEFAULTTONULL)) return;
    if (!GetWindowRect(hwnd, &win) || !GetClientRect(hwnd, &client) || !ClientToScreen(hwnd, &origin)) return;
    /* The saved rectangle is the client area: keep the current borders and menu bar around it */
    SetWindowPos(hwnd, NULL, target.left - (origin.x - win.left), target.top - (origin.y - win.top),
                 target.right - target.left + (win.right - win.left) - client.right,
                 target.bottom - target.top + (win.bottom - win.top) - client.bottom,
                 SWP_NOZORDER | SWP_NOACTIVATE);
}

static void CALLBACK on_show(HWINEVENTHOOK h, DWORD event, HWND hwnd, LONG object, LONG child,
                             DWORD thread, DWORD time)
{
    if (object != OBJID_WINDOW || child != CHILDID_SELF || GetAncestor(hwnd, GA_PARENT) != GetDesktopWindow()
        || !GetMenu(hwnd))
        return;
    apply(hwnd);
    UnhookWinEvent(hook);
    PostQuitMessage(0);
}

static DWORD WINAPI restore_thread(void *arg)
{
    MSG msg;

    if (!read_saved()) return 0;
    hook = SetWinEventHook(EVENT_OBJECT_SHOW, EVENT_OBJECT_SHOW, NULL, on_show, GetCurrentProcessId(), 0,
                           WINEVENT_OUTOFCONTEXT);
    if (!hook) return 0;
    while (GetMessageW(&msg, NULL, 0, 0) > 0) DispatchMessageW(&msg);
    return 0;
}

/* Called from DllMain: QtWebEngineProcess.exe loads this DLL too */
void start_window_restore(void)
{
    WCHAR path[MAX_PATH];
    WCHAR *exe = path;
    HANDLE thread;

    if (!GetModuleFileNameW(NULL, path, MAX_PATH)) return;
    for (WCHAR *p = path; *p; p++)
        if (*p == L'\\') exe = p + 1;
    if (lstrcmpiW(exe, L"PreForm.exe")) return;
    if ((thread = CreateThread(NULL, 0, restore_thread, NULL, 0, NULL))) CloseHandle(thread);
}
