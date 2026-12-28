# Concurrent reads in PostgreSQL and MySQL: patches and scripts

What happens when up to 64 sessions read the same in-memory table at the same time, compared with 64 sessions that each read their own?
This repository holds the patches and the scripts behind three articles:

1. [Sharing a table cost 64 PostgreSQL scans 6%. Giving each its own block order turned that into a gain of 3 to 4%](https://kazukikandakk.com/experiment.html?id=22)
2. [TOAST makes concurrent scans slower in PostgreSQL](https://kazukikandakk.com/experiment.html?id=23)
3. [Where do concurrent reads collide in PostgreSQL and MySQL?](https://kazukikandakk.com/experiment.html?id=24)

The results are in the articles. The raw measurements are not in this repository.

**The patches are for experiments only. Don't use them on data you care about.**

## The PostgreSQL patches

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

## The MySQL patches

They apply to MySQL 9.7.4.

**`mysql/upper/upper-private-mysql.patch`** lets a session search a primary key index in its own copies of the pages above the leaves.
It adds the global variable `innodb_btr_upper_private`, which is a sum:

| Value | Meaning |
|---|---|
| 1 | own copy of the root page |
| 2 | own copies of the internal pages below the root |
| 4 | the shared pages are still pinned and latched (a control: it has to stay slow) |
| 8 | the lock of the whole index is not taken |
| 16 | the search is counted in `btr_cur_n_non_sea`, as in the released code |

The default, 16, behaves like the released code. 0 is the same without the counter. With 11, a session shares nothing above the leaves once it has made its copies.
The parts 1 to 8 only change searches of a primary key in a database called `bench`, and only while the adaptive hash index is off (the default). The copies are never updated, so they are only valid while nobody writes to the tables.

**`mysql/counter/part.patch`** splits the two search counters into 128 parts each. **`mysql/counter/gate.patch`** counts only while the adaptive hash index is on; no result in the article comes from it.
`mysql/counter/Dockerfile.fix97` builds four servers from one source tree: as released, without the counters, and with each of the two patches. `scripts/ec2_driver17.sh` shows how: the Dockerfile, `entry.sh`, both patches and `mysql-9.7.4.tar.gz` have to be in one directory.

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

Article 3 ("–" means that the measurement script does it itself):

| Question | Server | Measurement | Whole batch | Table |
|---|---|---|---|---|
| MySQL: one table or a table each? | `mysql/mysql_up.sh` | `mysql/myscan.py` | `mysql/ec2_driver12.sh` | `mysql/table_same.py` |
| PostgreSQL: the same rows and questions | `pgsame/pgsame_up.sh` | `pgsame/pgscan.py` | `scripts/ec2_driver18.sh`, part 1 | `mysql/table_same.py` |
| MySQL: what do the sessions share on the way down the index? | `mysql/mysql_up.sh` | `mysql/upper/myupper.py` | `scripts/ec2_driver18.sh`, part 2 | `mysql/upper/table_upper.py` |
| Does MySQL pick the index by itself? (8.4.13) | – | `choice/choice.py` | – | – |
| How many searches does the counter miss? | – | `mysql/counter/lost_counts.sh` | – | – |
| The counter on x86, and sysbench | `mysql/counter/Dockerfile.fix97` | `mysql/counter/repro.sh`, `mysql/counter/run_sysbench.sh` | `scripts/ec2_driver17.sh` | `mysql/counter/table_sysbench.py` |

## Running it

You need Linux on arm64, Docker, bash, Python 3 and root. The compiler flags include `-mbranch-protection=standard`, which exists only on arm64; remove it from the Dockerfiles for x86.
The articles used an AWS c8g.16xlarge: 64 cores, 128 GB of memory, and a 200 to 250 GB disk. The x86 part of article 3 ran on a c7a.16xlarge.

The scripts reserve 2 MB pages for the whole host, drop its page cache, and stop and remove their own containers and volumes. **Use a machine that does nothing else.**
With `PERF=1`, the default of most batches, they also change kernel settings for `perf`, install it with `apt` (the package is for Ubuntu on AWS), and copy the server's binary into the host's file system for the function names. Use `PERF=0` anywhere else. `scripts/ec2_driver17.sh` has no such switch: run it only on a throwaway Ubuntu machine on AWS.

Containers and volumes that already have the names the scripts use are deleted, whoever made them. The directories given as `WORK`, `PGWORK` and `MYWORK` have to be empty ones of their own, because the scripts delete files in them.

A batch goes on when a single measurement fails. The first line of every table for article 3 has the number of runs that were not ok; it has to be 0.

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

### Article 3

The two batches need `compress/pool.txt` from the steps above, also for the parts that only read short rows. Nothing here depends on the arm64 compiler flag. From the top directory:

```bash
# MySQL, official image, all five queries (about 40 minutes with perf; PERF=0 leaves the profiles out)
sudo env IMG=mysql:9.7.4 P2=0 P3=0 O=results/mysql bash mysql/ec2_driver12.sh
python3 mysql/table_same.py results/mysql/main.json

# the changed MySQL: builds the source in a container and packs the result as mysql/upper/thin/my.tgz
sudo bash mysql/upper/build.sh

# PostgreSQL on the same rows (part 1), then the changed MySQL (part 2); it prints only the progress
sudo env REPS=6 MODES=16,0,8,1,3,11,15 FULL=0,11 O=results/both bash scripts/ec2_driver18.sh
cat results/both/table-pg.txt results/both/table-upper.txt
```

Part 2 alone, on a small machine:

```bash
sudo env PARTS=2 TABLES=2 NS=2 RS=60000 POOL=512M MYHPAGES=400 PERF=0 REPS=6 P2=1 MODES=16,0,3,11,15 FULL=0,11 O=results/small3 bash scripts/ec2_driver18.sh
```

These run on any machine with Docker, x86 or arm64, with the official images:

```bash
python3 choice/choice.py mysql    # and: pg
bash mysql/counter/lost_counts.sh mysql:9.7.4
```

`mysql/counter/repro.sh` needs no Docker, only bash, GNU `date`, the `mysql` client, and a MySQL server whose `root` can log in without a password (or set `MYSQL` to the client command with its options). It drops the database `counter_repro` if there is one, creates it again and leaves it there.

### The other builds

- `order/Dockerfile` builds the server of article 1 (`docker build -t pgorder:19.0r order`). `order/thin/Dockerfile` says how to make its `pg.tgz`. `order/regress.sh` runs the regression tests with changed orders, and `upper/suite.sh` with the private index pages.
- `toastfix/Dockerfile` builds three servers from PostgreSQL commit `9d882c10`. It needs patches by other people, which are not included here:
  - `toastfix/base.tgz`: the source of that commit, made with `git archive --prefix=base/ 9d882c10 | gzip > base.tgz`
  - `toastfix/patches/v15-*.patch`: the ten patches of Direct TOAST v15 by Hannu Krosing, from [its commitfest entry](https://commitfest.postgresql.org/patch/7267/)
  - `toastfix/patches/root-0002-on-9d882c10.patch`: the second patch of [Thomas Munro's series](https://commitfest.postgresql.org/patch/4419/). The first one is already in PostgreSQL. Nine of its ten hunks apply as posted; the tenth, in `nbtpage.c`, has to be placed by hand, because the code there now calls `_bt_getmeta()`
  - `toastfix/patches/scan-order.patch`: a copy of `order/scan-order.patch`

## License

The PostgreSQL License, see [LICENSE](LICENSE). The PostgreSQL patches contain lines of PostgreSQL.

The three `.patch` files under `mysql/` contain lines of MySQL and are under the GNU General Public License, version 2, see [mysql/LICENSE](mysql/LICENSE). Everything else under `mysql/` is under the PostgreSQL License, like the rest.
