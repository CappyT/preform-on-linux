/*
 * getaddrinfo for mDNS (.local) host names.
 *
 * After DnsStartMulticastQuery finds a printer, PreForm connects to "<name>.local" through
 * ws2_32's getaddrinfo. Windows resolves .local names over mDNS itself. Wine passes them to
 * the host's getaddrinfo, and the Steam Runtime container that umu and Proton use has no
 * nss-mdns, so the lookup fails and the printer never connects.
 *
 * The first DnsStartMulticastQuery call points the getaddrinfo import of every loaded module
 * at hook_getaddrinfo. A .local name is resolved with a one-shot mDNS A query (the querier in
 * mdns.c) and handed to the real getaddrinfo as a numeric address, so the result is allocated
 * by ws2_32 and freeaddrinfo stays correct. Other names, and .local names that get no mDNS
 * answer, go to the real getaddrinfo unchanged.
 */
#define PSAPI_VERSION 2
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windns.h>
#include <psapi.h>
#include <string.h>

#define RESOLVE_TIMEOUT_MS 2000
#define MAX_MODULES 1024

extern HMODULE real_dnsapi;
DNS_STATUS mdns_start_query(PMDNS_QUERY_REQUEST req, PMDNS_QUERY_HANDLE handle, int oneshot); /* mdns.c */

typedef INT (WSAAPI *getaddrinfo_fn)(const char *, const char *, const ADDRINFOA *, ADDRINFOA **);
static getaddrinfo_fn real_getaddrinfo;
static void (WINAPI *pDnsFree)(void *, DNS_FREE_TYPE);

struct answer {
    HANDLE done;
    volatile LONG found;
    DWORD addr;
};

static int is_local_name(const char *name)
{
    size_t n = strlen(name);
    if (n && name[n - 1] == '.') n--;
    return n > 6 && !_strnicmp(name + n - 6, ".local", 6);
}

static VOID WINAPI on_answer(PVOID ctx, PMDNS_QUERY_HANDLE handle, PDNS_QUERY_RESULT res)
{
    struct answer *a = ctx;
    for (PDNS_RECORDW r = (PDNS_RECORDW)res->pQueryRecords; r; r = r->pNext) {
        if (r->wType != DNS_TYPE_A || r->Flags.S.Section != DnsSectionAnswer) continue;
        if (!InterlockedCompareExchange(&a->found, 1, 0)) {
            a->addr = r->Data.A.IpAddress;
            SetEvent(a->done);
        }
        break;
    }
    if (res->pQueryRecords) pDnsFree(res->pQueryRecords, DnsFreeRecordList);
}

/* One-shot mDNS A lookup; fills ip (dotted quad) and returns 1 on an answer */
static int mdns_resolve(const char *name, char *ip, size_t ipsz)
{
    WCHAR wname[DNS_MAX_NAME_BUFFER_LENGTH];
    MDNS_QUERY_REQUEST req = { DNS_QUERY_REQUEST_VERSION1 };
    MDNS_QUERY_HANDLE handle;
    struct answer a = { 0 };
    IN_ADDR in;

    if (!pDnsFree && !(pDnsFree = (void *)GetProcAddress(real_dnsapi, "DnsFree"))) return 0;
    if (!MultiByteToWideChar(CP_UTF8, 0, name, -1, wname, DNS_MAX_NAME_BUFFER_LENGTH)) return 0;
    if (!(a.done = CreateEventW(NULL, TRUE, FALSE, NULL))) return 0;
    req.Query = wname;
    req.QueryType = DNS_TYPE_A;
    req.pQueryCallback = on_answer;
    req.pQueryContext = &a;
    if (mdns_start_query(&req, &handle, 1) != ERROR_SUCCESS) {
        CloseHandle(a.done);
        return 0;
    }
    WaitForSingleObject(a.done, RESOLVE_TIMEOUT_MS);
    DnsStopMulticastQuery(&handle);
    CloseHandle(a.done);
    if (!a.found) return 0;
    in.S_un.S_addr = a.addr;
    return !!inet_ntop(AF_INET, &in, ip, ipsz);
}

static INT WSAAPI hook_getaddrinfo(const char *node, const char *service, const ADDRINFOA *hints, ADDRINFOA **res)
{
    char ip[INET_ADDRSTRLEN];

    /*
     * mDNS here is IPv4 only, like the querier. With AI_CANONNAME the canonical name comes
     * back as the address, not the .local name.
     */
    if (node && is_local_name(node)
        && (!hints || ((hints->ai_family == AF_UNSPEC || hints->ai_family == AF_INET)
                       && !(hints->ai_flags & AI_NUMERICHOST)))
        && mdns_resolve(node, ip, sizeof(ip))) {
        ADDRINFOA h = { 0 };
        if (hints) h = *hints;
        h.ai_family = AF_INET;
        h.ai_flags |= AI_NUMERICHOST;
        if (!real_getaddrinfo(ip, service, &h, res)) return 0;
    }
    return real_getaddrinfo(node, service, hints, res);
}

/* Point every import table slot that holds the real getaddrinfo at the hook */
static void patch_module(HMODULE mod)
{
    BYTE *base = (BYTE *)mod;
    IMAGE_NT_HEADERS *nt = (IMAGE_NT_HEADERS *)(base + ((IMAGE_DOS_HEADER *)base)->e_lfanew);
    IMAGE_DATA_DIRECTORY *dir = &nt->OptionalHeader.DataDirectory[IMAGE_DIRECTORY_ENTRY_IMPORT];

    if (!dir->VirtualAddress || !dir->Size) return;
    for (IMAGE_IMPORT_DESCRIPTOR *d = (IMAGE_IMPORT_DESCRIPTOR *)(base + dir->VirtualAddress); d->Name; d++) {
        if (_stricmp((char *)base + d->Name, "ws2_32.dll")) continue;
        for (IMAGE_THUNK_DATA *t = (IMAGE_THUNK_DATA *)(base + d->FirstThunk); t->u1.Function; t++) {
            DWORD old;
            if ((getaddrinfo_fn)t->u1.Function != real_getaddrinfo) continue;
            if (!VirtualProtect(&t->u1.Function, sizeof(t->u1.Function), PAGE_READWRITE, &old)) continue;
            t->u1.Function = (ULONG_PTR)hook_getaddrinfo;
            VirtualProtect(&t->u1.Function, sizeof(t->u1.Function), old, &old);
        }
    }
}

static BOOL CALLBACK install(PINIT_ONCE once, void *param, void **ctx)
{
    HMODULE mods[MAX_MODULES], self = NULL, ws2;
    DWORD needed;

    if (!(ws2 = GetModuleHandleW(L"ws2_32.dll"))
        || !(real_getaddrinfo = (getaddrinfo_fn)GetProcAddress(ws2, "getaddrinfo")))
        return TRUE;
    GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                       (LPCWSTR)install, &self);
    if (!EnumProcessModules(GetCurrentProcess(), mods, sizeof(mods), &needed)) return TRUE;
    if (needed > sizeof(mods)) needed = sizeof(mods);
    for (DWORD i = 0; i < needed / sizeof(HMODULE); i++)
        if (mods[i] != self) patch_module(mods[i]);
    return TRUE;
}

/*
 * Called from DnsStartMulticastQuery: PreForm browses for printers before it resolves any of
 * them, and by then every statically linked module's imports are bound.
 */
void install_getaddrinfo_hook(void)
{
    static INIT_ONCE once = INIT_ONCE_STATIC_INIT;
    InitOnceExecuteOnce(&once, install, NULL, NULL);
}
