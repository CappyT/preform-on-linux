/*
 * Check for the .local getaddrinfo hook in the dnsapi proxy (tests/resolve-local.sh runs it).
 *
 *   resolve-local.exe <name.local> <expected IPv4>
 *
 * Starts and stops an mDNS browse the way PreForm does (that installs the hook), then
 * resolves the name with getaddrinfo. Exit 0 when the expected address comes back.
 */
#include <winsock2.h>
#include <ws2tcpip.h>
#include <windns.h>
#include <stdio.h>
#include <string.h>

static VOID WINAPI ignore(PVOID ctx, PMDNS_QUERY_HANDLE h, PDNS_QUERY_RESULT res)
{
    if (res->pQueryRecords) DnsFree(res->pQueryRecords, DnsFreeRecordList);
}

int main(int argc, char **argv)
{
    MDNS_QUERY_REQUEST req = { DNS_QUERY_REQUEST_VERSION1 };
    MDNS_QUERY_HANDLE handle;
    struct addrinfo hints = { 0 }, *res, *p;
    WSADATA wsa;
    int rc, ok = 0;

    if (argc != 3) {
        fprintf(stderr, "usage: %s <name.local> <expected IPv4>\n", argv[0]);
        return 2;
    }
    WSAStartup(MAKEWORD(2, 2), &wsa);
    req.Query = L"_formlabs_formule._tcp.local";
    req.QueryType = DNS_TYPE_PTR;
    req.pQueryCallback = ignore;
    if (DnsStartMulticastQuery(&req, &handle) != ERROR_SUCCESS) {
        fprintf(stderr, "DnsStartMulticastQuery failed: is the dnsapi proxy loaded (dnsapi=n,b)?\n");
        return 1;
    }
    DnsStopMulticastQuery(&handle);

    hints.ai_family = AF_UNSPEC;
    hints.ai_socktype = SOCK_STREAM;
    rc = getaddrinfo(argv[1], "35", &hints, &res);
    printf("getaddrinfo(%s) = %d\n", argv[1], rc);
    for (p = rc ? NULL : res; p; p = p->ai_next) {
        char buf[INET6_ADDRSTRLEN] = "";
        if (p->ai_family == AF_INET)
            inet_ntop(AF_INET, &((struct sockaddr_in *)p->ai_addr)->sin_addr, buf, sizeof(buf));
        printf("  %s\n", buf);
        if (!strcmp(buf, argv[2])) ok = 1;
    }
    if (!rc) freeaddrinfo(res);

    /* names outside .local must still reach the real resolver */
    rc = getaddrinfo("localhost", "35", &hints, &res);
    printf("getaddrinfo(localhost) = %d\n", rc);
    if (rc) ok = 0;
    else freeaddrinfo(res);

    printf("%s\n", ok ? "PASS" : "FAIL");
    return !ok;
}
