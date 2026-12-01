# TODO

- `tools/check.py`: `FETCHING_VERBS` is defined but nothing reads it; the shared
  `check_containerfile_rules` names RUN and ADD itself. Fix: delete the constant.
