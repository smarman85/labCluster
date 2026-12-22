# Transition from the first layout (one VCS connection resource without count).
moved {
  from = terrapod_vcs_connection.github
  to   = terrapod_vcs_connection.github[0]
}
