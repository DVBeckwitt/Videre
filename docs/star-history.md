# README star history

The [README banner](../assets/readme-banner.svg) plots GitHub stars by date.
The gold number on the vertical axis shows the latest count. The full chart
below uses the same [daily counts](../assets/star-history.json).

[![Videre's cumulative GitHub stars by date](../assets/star-history.svg)](../assets/star-history.svg)

The [Star history workflow](../.github/workflows/star-history.yml) refreshes the
banner and chart daily at 11:37 UTC, and can also be run manually from
[GitHub Actions](https://github.com/DVBeckwitt/Videre/actions/workflows/star-history.yml).
Scheduled runs can be delayed by GitHub. The source snapshot and SVG description
record the last refresh date. If a fetch or validation fails, the previous
committed figures remain available.

## Data and interpretation

The generator retrieves every page of GitHub's
[repository star history API](https://docs.github.com/en/rest/activity/starring?apiVersion=2026-03-10#get-repository-star-history).
It stores only aggregate weekly and daily counts, the repository name, source URL,
and retrieval date. No stargazer identities or credentials are stored.

The line is the cumulative sum of the daily counts returned by GitHub. It uses
steps to show daily changes without inventing intermediate measurements. GitHub
defines the day boundaries; they are not guaranteed to align with UTC. This is
a reconstruction from GitHub's current aggregate history, not an archive of the
headline star count observed on each past date. Removed stars and account changes
can affect the returned history.

## Reproduce or update

Use Python 3.13; no extra packages are required. From the repository root:

```sh
python -m unittest discover -s tools -p test_star_history.py -v
python tools/star_history.py --input assets/star-history.json --banner assets/readme-banner.svg
```

The offline command regenerates both figures from the committed snapshot.
To fetch fresh data and update all three files, run

```sh
python tools/star_history.py --banner assets/readme-banner.svg
```

The API supports public reads. Set `GH_TOKEN` in the environment if authentication
is needed for rate limits; never put a token in a command argument or tracked file.
The workflow uses GitHub's built-in token. Pull requests run validation with read
access; only the update job on this repository's `master` branch can commit the
three assets. Its bot commits do not trigger another Actions run.

Edit the banner artwork outside the `BEGIN STAR HISTORY` and `END STAR HISTORY`
markers in `assets/readme-banner.svg`. The generator replaces only the content
between those markers. Edit `tools/star_history.py` to change the count or chart
layout. The full chart uses the logo from `assets/icon.svg`. Regenerate both
figures after edits. CI checks them against the snapshot on Linux and Windows.
