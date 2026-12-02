#!/usr/bin/env python3
"""Run the notification regression with a patched TDLib checkout and a native tddb build."""
import argparse
import os
from pathlib import Path
import platform
import shlex
import subprocess
import tempfile


def method(source, signature):
    start = source.index(signature)
    end = source.index("\n}", start) + 2
    return source[start:end]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("td_source", type=Path, help="patched TDLib source tree")
    parser.add_argument("host_build", type=Path, help="TDLib native CMake build with tddb, tdactor and tdutils")
    parser.add_argument("--generated", type=Path, help="TDLib generated API include directory")
    args = parser.parse_args()
    source = args.td_source.resolve()
    build = args.host_build.resolve()
    generated = args.generated or source / "td/generate/auto"
    # Use the same tddb headers as the native archives if they were built in a separate checkout.
    entries = (build / "CMakeCache.txt").read_text().splitlines()
    db_source = Path(next(line.split("=", 1)[1] for line in entries if line.startswith("CMAKE_HOME_DIRECTORY:")))
    messages = (source / "td/telegram/MessagesManager.cpp").read_text()
    notifications = (source / "td/telegram/NotificationManager.cpp").read_text()
    methods = [method(messages, signature) for signature in (
        "template <class Method, class... Args>\nstatic void send_message_group_action",
        "Result<bool> MessagesManager::is_message_notification_group_id_reserved",
        "MessagesManager::Dialog *MessagesManager::get_cached_notification_group_dialog",
        "void MessagesManager::restore_notification_group_index",
        "MessagesManager::Dialog *MessagesManager::get_indexed_notification_group_dialog",
        "vector<NotificationGroupKey> MessagesManager::get_message_notification_group_keys_from_database",
        "bool MessagesManager::split_shared_notification_group",
        "bool MessagesManager::is_cached_message_group_owner",
        "NotificationGroupId MessagesManager::get_dialog_notification_group_id",
        "NotificationGroupFromDatabase MessagesManager::get_message_notification_group_force",
    )]
    methods += [method(notifications, signature) for signature in (
        "bool NotificationManager::can_use_notification_group",
        "bool NotificationManager::can_apply_message_group_update",
        "void NotificationManager::try_reuse_notification_group_id",
        "bool NotificationManager::load_group_force",
        "NotificationGroupId NotificationManager::get_next_notification_group_id",
    )]
    test_file = Path(__file__).with_suffix(".cpp")
    archives = [build / name for name in ("tddb/libtddb.a", "tdactor/libtdactor.a",
                                          "tdutils/libtdutils.a", "sqlite/libtdsqlite.a")]
    openssl = shlex.split(subprocess.check_output(["pkg-config", "--libs", "openssl"], text=True))
    with tempfile.TemporaryDirectory() as tmpdir:
        tmp = Path(tmpdir)
        (tmp / "notification-group-methods.inc").write_text("\n".join(methods))
        includes = [tmp, source, db_source / "tddb", source / "tdactor", source / "tdutils",
                    build / "tdutils", generated, source / "tdnet"]
        linker = "-Wl,-dead_strip" if platform.system() == "Darwin" else "-Wl,--gc-sections"
        exe = tmp / "notification-group-test"
        subprocess.run([
            os.environ.get("CXX", "c++"), "-std=c++17", "-O1", "-fno-rtti", "-ffunction-sections",
            "-fdata-sections", linker, *(f"-I{x}" for x in includes), test_file,
            source / "td/telegram/DialogId.cpp", source / "td/telegram/NotificationGroupInfo.cpp",
            *archives, *openssl, "-lz", "-pthread", "-o", exe,
        ], check=True)
        db_dir = tmp / "db"
        db_dir.mkdir()
        subprocess.run([exe, db_dir], check=True)


if __name__ == "__main__":
    main()
