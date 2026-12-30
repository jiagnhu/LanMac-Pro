// Shared by MeshSocket.c and RelaySocket.c.
#include <sys/param.h>
#include <sys/socket.h>
#include <sys/sysctl.h>
#include <net/if.h>
#include <net/route.h>
#include <netinet/in.h>
#include <stdlib.h>
#include <string.h>

// The network card of the default route, Wi-Fi or a cable, or 0. Not the virtual one of a proxy.
// Asked every time, as it can change.
static unsigned real_card(int family) {
    int what[] = {CTL_NET, PF_ROUTE, 0, family, NET_RT_FLAGS, RTF_GATEWAY};
    size_t size = 0;
    if (sysctl(what, 6, NULL, &size, NULL, 0) || !size) return 0;
    size += size / 2; // Routes may come in between.
    char *all = malloc(size);
    if (!all) return 0;
    unsigned found = 0;
    if (!sysctl(what, 6, all, &size, NULL, 0)) {
        for (size_t at = 0; at + sizeof(struct rt_msghdr) <= size;) {
            const struct rt_msghdr *route = (const struct rt_msghdr *)(all + at);
            const struct sockaddr *to = (const struct sockaddr *)(route + 1);
            if (!route->rtm_msglen) break;
            at += route->rtm_msglen;
            char name[IF_NAMESIZE];
            int any = to->sa_family == AF_INET ? ((const struct sockaddr_in *)to)->sin_addr.s_addr == INADDR_ANY
                    : to->sa_family == AF_INET6 && IN6_IS_ADDR_UNSPECIFIED(&((const struct sockaddr_in6 *)to)->sin6_addr);
            if (!any || !(route->rtm_flags & RTF_UP) || !if_indextoname(route->rtm_index, name) || strncmp(name, "en", 2)) continue;
            int first = !(route->rtm_flags & RTF_IFSCOPE); // The one in use. The others only serve their own card.
            if (first || !found) found = route->rtm_index;
            if (first) break;
        }
    }
    free(all);
    return found;
}
