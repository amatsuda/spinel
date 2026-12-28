This branch holds one workflow, started by hand, that runs the checks a pull
request to matz/spinel needs, on a branch or commit of this fork:

    gh workflow run check.yml -R amatsuda/spinel -f ref=BRANCH_OR_SHA

It builds the compiler once and hands the tree to the other jobs. `check.sh`
has the steps. Nothing of Spinel's is on this branch; see `master`.
