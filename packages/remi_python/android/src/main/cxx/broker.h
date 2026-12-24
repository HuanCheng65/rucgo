// App 这一侧：替隔离进程开文件、建连接。
#pragma once

struct mount {
    const char *at;      // Python 看到的位置，如 /work
    const char *folder;  // 真实的文件夹
    int writable;
};

// 一直答到对方关掉。在自己的线程里调用；文件只在 [mounts] 里（以 at 为空的一项结尾）。
void broker_serve(int channel, const struct mount *mounts);
