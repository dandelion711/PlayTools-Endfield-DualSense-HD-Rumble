#include <assert.h>
#include <stdlib.h>
#include "../../PlayTools/Haptics/EndfieldStream.h"

int main(void) {
    char root[] = "/private/tmp/ef-test.XXXXXX";
    assert(mkdtemp(root));
    char dir[200], link[100], alias[120], path[220], marker[240];
    snprintf(dir, sizeof dir, "%s/%090d", root, 1);
    snprintf(link, sizeof link, "%s/cache", root);
    snprintf(alias, sizeof alias, "%s/ef-pcm", link);
    snprintf(path, sizeof path, "%s/ef-pcm", dir);
    snprintf(marker, sizeof marker, "%s.link", path);
    assert(!mkdir(dir, 0700) && !symlink(dir, link));
    struct sockaddr_un a;
    assert(!motionClientAddress(&a, path));
    assert(motionAddress(&a, alias));
    int server = socket(AF_UNIX, SOCK_STREAM, 0);
    assert(server >= 0 && !bind(server, (struct sockaddr *)&a, sizeof a) && !listen(server, 1));
    assert(!symlink(alias, marker));
    int client = motionConnect(path);
    assert(client >= 0);
    close(client);
    assert(!unlink(marker) && !symlink(root, marker));
    assert(!motionClientAddress(&a, path));
    close(server);
    assert(!unlink(marker) && !unlink(path) && !unlink(link) && !rmdir(dir) && !rmdir(root));
    puts("Long socket connection and mismatched alias rejection passed");
}
