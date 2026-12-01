# scripts/bake_packages.R
# Pre-install bibliometrix and dependencies into the bundled R-Portable library.
# Dependencies are CRAN Windows binaries; bibliometrix itself may be installed
# from CRAN source when the Windows binary lags and NeedsCompilation is "no"
# (build machine only — runtime updates in launch_app.R remain binary-only).
#
#
# Usage (from repo root), either layout:
#   .\R-Portable\bin\Rscript.exe scripts\bake_packages.R
#   .\R-Portable\App\R-Portable\bin\Rscript.exe scripts\bake_packages.R

cran_repo <- "https://cloud.r-project.org"
args <- commandArgs(trailingOnly = FALSE)
file_arg <- grep("^--file=", args, value = TRUE)
script_dir <- if (length(file_arg)) {
  dirname(normalizePath(sub("^--file=", "", file_arg)))
} else {
  getwd()
}
root <- normalizePath(file.path(script_dir, ".."))

find_r_home <- function(root) {
  candidates <- c(
    file.path(root, "R-Portable"),                          # portable-r-windows
    file.path(root, "R-Portable", "App", "R-Portable")      # PortableApps layout
  )
  for (cand in candidates) {
    if (dir.exists(file.path(cand, "library")) &&
        (file.exists(file.path(cand, "bin", "Rscript.exe")) ||
         file.exists(file.path(cand, "bin", "x64", "Rscript.exe")))) {
      return(cand)
    }
  }
  NA_character_
}

r_home <- find_r_home(root)
if (is.na(r_home)) {
  stop(
    "Could not find R under R-Portable. Expected either:\n",
    "  R-Portable\\bin\\Rscript.exe  (portable-r-windows)\n",
    "  R-Portable\\App\\R-Portable\\bin\\Rscript.exe  (PortableApps)",
    call. = FALSE
  )
}
lib <- file.path(r_home, "library")

message("Baking packages into: ", lib)
message("R version: ", R.version.string)

options(
  repos = c(CRAN = cran_repo),
  pkgType = "binary",
  install.packages.compile.from.source = "never",
  Ncpus = max(1L, parallel::detectCores(logical = TRUE) - 1L)
)

# Prefer installing into the bundled library.
.libPaths(c(lib, .libPaths()))

pkgs <- c("bibliometrix")

message("Installing CRAN binary packages (including Suggests): ", paste(pkgs, collapse = ", "))
# Include Suggests so Biblioshiny does not try to download extras at runtime.
install.packages(
  pkgs,
  lib = lib,
  repos = cran_repo,
  type = "binary",
  dependencies = c("Depends", "Imports", "LinkingTo", "Suggests")
)

if (!requireNamespace("bibliometrix", quietly = TRUE, lib.loc = lib)) {
  stop("bibliometrix failed to install into the portable library.", call. = FALSE)
}

upgrade_bibliometrix_from_source_if_needed <- function(current_ver) {
  ap <- tryCatch(
    utils::available.packages(
      repos = cran_repo,
      type = "source",
      filters = c("R_version", "OS_type", "subarch")
    ),
    error = function(e) NULL
  )
  if (is.null(ap) || !"bibliometrix" %in% rownames(ap)) {
    return(invisible(FALSE))
  }
  src_ver <- ap["bibliometrix", "Version"]
  if (package_version(src_ver) <= package_version(current_ver)) {
    return(invisible(FALSE))
  }
  needs <- tolower(ap["bibliometrix", "NeedsCompilation"] %||% "")
  if (!identical(needs, "no")) {
    warning(
      "Bundled bibliometrix ", current_ver, " is behind CRAN source ", src_ver, ".\n",
      "The source package needs compilation; CRAN has no newer Windows binary for ",
      R.version.string, " yet. End users still receive binaries only at runtime.",
      call. = FALSE
    )
    return(invisible(FALSE))
  }
  message(
    "CRAN Windows binary is ", current_ver, "; CRAN source is ", src_ver,
    ". Installing bibliometrix from source (NeedsCompilation: no; build machine only)."
  )
  utils::install.packages(
    "bibliometrix",
    lib = lib,
    repos = cran_repo,
    type = "source",
    dependencies = FALSE
  )
  invisible(TRUE)
}

`%||%` <- function(x, y) if (is.null(x) || length(x) < 1L || is.na(x) || !nzchar(x)) y else x

ver <- as.character(utils::packageVersion("bibliometrix", lib.loc = lib))
upgrade_bibliometrix_from_source_if_needed(ver)
ver <- as.character(utils::packageVersion("bibliometrix", lib.loc = lib))
message("SUCCESS: bibliometrix ", ver, " is baked into R-Portable.")

message("Optional: run scripts/trim_r_portable.ps1 to shrink the installer.")
