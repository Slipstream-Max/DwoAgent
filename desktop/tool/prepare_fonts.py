"""Prepare the two UI font files locally from Huawei's unmodified distribution."""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import shutil
import tempfile
from urllib.request import urlopen
from zipfile import ZipFile

SOURCE = "https://developer.huawei.com/consumer/en/doc/design-guides/font-0000001828772001"
ARCHIVE = "https://developer.huawei.com/images/download/next/HarmonyOS-Sans.zip"
FONTS = {
    "HarmonyOS_SansSC_Regular.ttf": "984cf609545acee8ef060780fb70fc3099b058c0553416331b6e863fdf7c26fa",
    "HarmonyOS_SansSC_Semibold.ttf": "794eaca447316607a98d46b9d3269271c285a19dfd26cad608e3e52368eb855e",
}
DEST = Path(__file__).resolve().parents[1] / "assets/fonts/harmonyos_sans_sc"


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", type=Path, help="use an existing HarmonyOS-Sans.zip instead of downloading")
    parser.add_argument("--check", action="store_true", help="check existing files only")
    opts = parser.parse_args()
    missing = []
    for name, expected in FONTS.items():
        file = DEST / name
        if file.is_file():
            if hashlib.sha256(file.read_bytes()).hexdigest() != expected:
                raise SystemExit(f"Unexpected file, will not overwrite {file}")
        else:
            missing.append(name)
    if not missing:
        print("Both UI font hashes match.")
        return
    if opts.check:
        raise SystemExit("Missing " + ", ".join(missing))
    print(f"Huawei distributes these fonts under its own terms. See {SOURCE}")
    with tempfile.TemporaryDirectory(prefix="dwo-fonts-") as folder:
        archive = opts.archive
        if archive is None:
            archive = Path(folder) / "fonts.zip"
            with urlopen(ARCHIVE, timeout=90) as source, archive.open("xb") as output:
                if not source.url.startswith("https://"):
                    raise SystemExit("Unexpected download redirect")
                shutil.copyfileobj(source, output)
        verified = {}
        with ZipFile(archive) as z:
            for name in missing:
                member = z.getinfo(f"HarmonyOS Sans/HarmonyOS_SansSC/{name}")
                if member.file_size > 12 * 1024 * 1024:
                    raise SystemExit(f"Unexpected size for {name}")
                data = z.read(member)
                if hashlib.sha256(data).hexdigest() != FONTS[name]:
                    raise SystemExit(f"Unexpected hash for {name}. Check Huawei's current distribution.")
                verified[name] = data
        DEST.mkdir(parents=True, exist_ok=True)
        for name, data in verified.items():
            with (DEST / name).open("xb") as file:
                file.write(data)
            print(f"Verified {name}")


if __name__ == "__main__":
    main()
