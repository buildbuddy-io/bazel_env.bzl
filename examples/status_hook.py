import os
import sys

from python.runfiles import runfiles


def main() -> None:
    rf = runfiles.Create()
    if rf is None:
        sys.exit("ERROR: runfiles.Create() returned None")
    data_path = rf.Rlocation("_main/status_hook_data.txt")
    if not data_path or not os.path.isfile(data_path):
        sys.exit(f"ERROR: could not resolve _main/status_hook_data.txt (got {data_path!r})")
    with open(data_path, encoding="utf-8") as f:
        payload = f.read().strip()
    print(f"py_hook_data={payload}")
    print(f"py_hook_name={os.environ['BAZEL_ENV_NAME']}")
    print(f"py_hook_label={os.environ['BAZEL_ENV_LABEL']}")
    print(f"py_hook_dir={os.environ['BAZEL_ENV_DIR']}")


if __name__ == "__main__":
    main()
