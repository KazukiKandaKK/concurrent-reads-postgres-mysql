# Concurrent scans in PostgreSQL: patches and scripts

What happens when up to 64 sessions scan the same in-memory table at the same time, compared with 64 sessions that each scan their own?
This repository holds the PostgreSQL patches and the scripts behind two articles:

1. [Sharing a table cost 64 PostgreSQL scans 6%. Giving each its own block order turned that into a gain of 3 to 4%](https://kazukikandakk.com/experiment.html?id=22)
2. [TOAST makes concurrent scans slower in PostgreSQL](https://kazukikandakk.com/experiment.html?id=23)

The results are in the articles. The raw measurements are not in this repository.

**The patches are for experiments only. Don't use them on data you care about.**

## The patches

Both apply to PostgreSQL 19.0, and everything they add is off by default.

**`order/scan-order.patch`** lets a session read the blocks of a table in a slightly different order.
The table is cut into groups of blocks. Scans go through the groups in the usual order, and only the order inside a group changes. Every block is still read exactly once.

| Setting | Meaning |
|---|---|
| `scan_order_mode` | 0: usual order, 1: rotated by `scan_order_key` blocks, 2: shuffled, with `scan_order_key` as the seed |
| `scan_order_group` | blocks per group |
| `scan_order_run` | neighbouring blocks that stay together when shuffling |
| `scan_trace_every` | write the time of every n-th block to `/tmp/scantrace` (0: off) |

**`upper/upper-private.patch`** goes on top of it. It lets a session search a TOAST index in its own copies of the pages above the leaves.
The copies are never updated, so the setting is only valid while nobody writes to the table.

| `toast_index_private` | Meaning |
|---|---|
| 0 | as released |
| 1 | own copy of the root page |
| 2 | own copies of the internal pages below the root |
| 3 | both |
| 7 | both, but the shared pages are still pinned and locked (a control: it has to stay slow) |

## Which script made which result

| Run | Question | Server | Measurement | Whole batch | Table |
|---|---|---|---|---|---|
| Article 1 | does an own block order per scan help? | `scripts/order64_up.sh` | `scripts/orderscan64.py` | `scripts/ec2_driver6.sh` | `scripts/table_order64.py` |
| Article 2, first run | the same with text, in the row and in TOAST | `scripts/order64_up.sh`, `scripts/text64_up.sh` | `scripts/textscan64.py` | `scripts/ec2_driver7.sh` | `scripts/table_text64.py` |
| Second run | without the TOAST index (Direct TOAST) | `toastfix/toast64_up.sh` | `toastfix/toast64.py` | `toastfix/ec2_driver8.sh` | `toastfix/table64.py` |
| Third run | with compressed text | `compress/compress64_up.sh` | `compress/compress64.py` | `compress/ec2_driver9.sh` | `compress/table_comp.py` |
| Fourth run | which index pages are crowded? | `upper/upper64_up.sh` | `upper/upper64.py` | `upper/ec2_driver10.sh` | `upper/table_upper.py` |
| Fifth run | own copies and own orders together | `upper/upper64_up.sh` | `upper/both64.py` | `upper/ec2_driver11.sh` | `upper/table_both.py` |

`results/ec2f` to `results/ec2k` in the comments are the output directories of these six runs, in this order.

## Running it

You need Linux on arm64, Docker, bash, Python 3 and root. The compiler flags include `-mbranch-protection=standard`, which exists only on arm64; remove it from the Dockerfiles for x86.
The articles used an AWS c8g.16xlarge: 64 cores, 128 GB of memory, and a 200 to 250 GB disk.

The scripts reserve 2 MB pages for the whole host, drop its page cache, and stop and remove their own containers and volumes. **Use a machine that does nothing else.**

This is the fifth run of the second article, from the top directory:

```bash
# the server: PostgreSQL 19.0 with both patches
docker build -t pgorder:19.0lz4 -f compress/Dockerfile order
docker build -t pgorder:19.0up upper
docker run --rm --entrypoint tar pgorder:19.0up czf - /pg > upper/thin/pg.tgz

# the text: plain-text files 84, 1342 and 2701 from Project Gutenberg
python3 compress/gen_book.py pool compress/pool.txt 84.txt 1342.txt 2701.txt
sha256sum compress/pool.txt    # the articles' version is in compress/pool.sha256

# load, measure, clean up (about 30 minutes on the 64-core machine)
sudo bash upper/ec2_driver11.sh
python3 upper/table_both.py results/ec2k
```

To try the machinery on a small machine first, make everything smaller:

```bash
sudo env TABLES=4 NS=2,4 LROWS=8192 SB=1GB LOADSB=512MB WAL=1GB PASS1=1 PERF=0 O=results/small bash upper/ec2_driver11.sh
```

The other builds:

- `order/Dockerfile` builds the server of article 1 (`docker build -t pgorder:19.0r order`). `order/thin/Dockerfile` says how to make its `pg.tgz`. `order/regress.sh` runs the regression tests with changed orders, and `upper/suite.sh` with the private index pages.
- `toastfix/Dockerfile` builds three servers from PostgreSQL commit `9d882c10`. It needs patches by other people, which are not included here:
  - `toastfix/base.tgz`: the source of that commit, made with `git archive --prefix=base/ 9d882c10 | gzip > base.tgz`
  - `toastfix/patches/v15-*.patch`: the ten patches of Direct TOAST v15 by Hannu Krosing, from [its commitfest entry](https://commitfest.postgresql.org/patch/7267/)
  - `toastfix/patches/root-0002-on-9d882c10.patch`: the second patch of [Thomas Munro's series](https://commitfest.postgresql.org/patch/4419/). The first one is already in PostgreSQL. Nine of its ten hunks apply as posted; the tenth, in `nbtpage.c`, has to be placed by hand, because the code there now calls `_bt_getmeta()`
  - `toastfix/patches/scan-order.patch`: a copy of `order/scan-order.patch`

## License

The PostgreSQL License, see [LICENSE](LICENSE). The patches contain lines of PostgreSQL.
