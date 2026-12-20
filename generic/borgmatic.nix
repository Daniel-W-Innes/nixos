{
  config,
  pkgs,
  secretsDir,
  ...
}:

let
  writeSuccessMetric = pkgs.writeShellApplication {
    name = "borgmatic-write-success-metric";
    runtimeInputs = [
      pkgs.borgbackup
      pkgs.coreutils
      pkgs.findutils
      pkgs.jq
      pkgs.systemd
      pkgs.util-linux
    ];
    text = ''
      set -euo pipefail
      dir=/var/lib/borgmatic
      tmp="$dir/borgmatic.prom.tmp"
      out="$dir/borgmatic.prom"
      exec 9>"$dir/.stats.lock"
      if ! flock -n 9; then
        exit 0
      fi
      info=""
      info=$(borg info --json --glob-archives 'borgmatic_{hostname}_*' /run/media/daniel/stb/repo 2>/dev/null) || true
      start=""
      end=""
      ucs=""
      tcs=""
      usize=""
      tsize=""
      dates=""
      days=""
      weeks=""
      months=""
      years=""
      count=""
      if [ -n "$info" ]; then
        start=$(printf '%s' "$info" | jq -r '[.archives[]] | sort_by(.end) | last | .start // empty' 2>/dev/null || true)
        end=$(printf '%s' "$info" | jq -r '[.archives[]] | sort_by(.end) | last | .end // empty' 2>/dev/null || true)
        ucs=$(printf '%s' "$info" | jq -r '.cache.stats.unique_csize // empty' 2>/dev/null || true)
        tcs=$(printf '%s' "$info" | jq -r '.cache.stats.total_csize // empty' 2>/dev/null || true)
        usize=$(printf '%s' "$info" | jq -r '.cache.stats.unique_size // empty' 2>/dev/null || true)
        tsize=$(printf '%s' "$info" | jq -r '.cache.stats.total_size // empty' 2>/dev/null || true)
        dates=$(printf '%s' "$info" | jq -r '.archives[].start // empty' 2>/dev/null | xargs -r -I{} date -d {} '+%F|%G-%V|%Y-%m|%Y' 2>/dev/null || true)
        count=$(printf '%s' "$info" | jq -r '.archives // [] | length' 2>/dev/null || true)
      fi
      if [ -n "$dates" ]; then
        days=$(printf '%s' "$dates" | cut -d'|' -f1 | sort -u | wc -l | tr -d ' ' || true)
        weeks=$(printf '%s' "$dates" | cut -d'|' -f2 | sort -u | wc -l | tr -d ' ' || true)
        months=$(printf '%s' "$dates" | cut -d'|' -f3 | sort -u | wc -l | tr -d ' ' || true)
        years=$(printf '%s' "$dates" | cut -d'|' -f4 | sort -u | wc -l | tr -d ' ' || true)
      fi
      listed=""
      listed=$(borg list --json /run/media/daniel/stb/repo 2>/dev/null) || true
      total=""
      if [ -n "$listed" ]; then
        total=$(printf '%s' "$listed" | jq -r '.archives // [] | length' 2>/dev/null || true)
      fi
      checks_root="''${STATE_DIRECTORY:-''${XDG_STATE_HOME:-$HOME/.local/state}}/borgmatic/checks"
      check_metrics=""
      for check in repository archives extract spot data; do
        newest=""
        newest=$(find "$checks_root" \( -name "$check" -o -path "*/$check/*" \) -type f -exec stat -c %Y {} + 2>/dev/null | sort -n | tail -1 || true)
        if [ -n "$newest" ]; then
          printf -v check_metrics '%s\nborgmatic_check_last_success{check="%s"} %s' "$check_metrics" "$check" "$newest"
        fi
      done
      spot_state="$dir/spot.state"
      spot_count=""
      spot_data=""
      if [ -n "''${INVOCATION_ID:-}" ]; then
        spot_vals=""
        spot_vals=$(journalctl _SYSTEMD_INVOCATION_ID="$INVOCATION_ID" -o json --no-pager 2>/dev/null | jq -r '.MESSAGE // empty | try capture("Spot check passed with a (?<count>[0-9.]+)% file count delta and a (?<data>[0-9.]+)% file data delta") catch empty | "\(.count) \(.data)"' 2>/dev/null | tail -1 || true)
        spot_count=$(printf '%s' "$spot_vals" | cut -d' ' -f1 || true)
        spot_data=$(printf '%s' "$spot_vals" | cut -d' ' -f2 || true)
        if [ -n "$spot_count" ] && [ -n "$spot_data" ]; then
          printf '{"spot_count":"%s","spot_data":"%s"}\n' "$spot_count" "$spot_data" > "$spot_state"
        fi
      fi
      if [ -f "$spot_state" ]; then
        spot_count=$(jq -r '.spot_count // empty' "$spot_state" 2>/dev/null || true)
        spot_data=$(jq -r '.spot_data // empty' "$spot_state" 2>/dev/null || true)
      fi
      {
        echo '# HELP borgmatic_last_success Unix time the most recent archive in the repository finished, 0 if the repository holds no archives.'
        echo '# TYPE borgmatic_last_success gauge'
        if [ -n "$end" ]; then
          echo "borgmatic_last_success $(date -d "$end" +%s)"
        else
          echo 'borgmatic_last_success 0'
        fi
      } > "$tmp"
      if [ -n "$start" ] && [ -n "$end" ]; then
        duration=$(( $(date -d "$end" +%s) - $(date -d "$start" +%s) ))
        {
          echo '# HELP borgmatic_last_backup_duration_seconds Duration of the most recent archive, from start to end.'
          echo '# TYPE borgmatic_last_backup_duration_seconds gauge'
          echo "borgmatic_last_backup_duration_seconds $duration"
        } >> "$tmp"
      fi
      if [ -n "$ucs" ]; then
        {
          echo '# HELP borgmatic_repository_deduplicated_size_bytes Compressed size of unique chunks in the repository.'
          echo '# TYPE borgmatic_repository_deduplicated_size_bytes gauge'
          echo "borgmatic_repository_deduplicated_size_bytes $ucs"
        } >> "$tmp"
      fi
      if [ -n "$tcs" ]; then
        {
          echo '# HELP borgmatic_repository_total_size_bytes Compressed size of all chunks in the repository, before deduplication.'
          echo '# TYPE borgmatic_repository_total_size_bytes gauge'
          echo "borgmatic_repository_total_size_bytes $tcs"
        } >> "$tmp"
      fi
      if [ -n "$usize" ]; then
        {
          echo '# HELP borgmatic_repository_deduplicated_uncompressed_size_bytes Uncompressed size of unique chunks in the repository.'
          echo '# TYPE borgmatic_repository_deduplicated_uncompressed_size_bytes gauge'
          echo "borgmatic_repository_deduplicated_uncompressed_size_bytes $usize"
        } >> "$tmp"
      fi
      if [ -n "$tsize" ]; then
        {
          echo '# HELP borgmatic_repository_total_uncompressed_size_bytes Uncompressed size of all chunks in the repository, before deduplication.'
          echo '# TYPE borgmatic_repository_total_uncompressed_size_bytes gauge'
          echo "borgmatic_repository_total_uncompressed_size_bytes $tsize"
        } >> "$tmp"
      fi
      if [ -n "$days" ]; then
        {
          echo '# HELP borgmatic_archive_days Number of distinct days that hold borgmatic archives.'
          echo '# TYPE borgmatic_archive_days gauge'
          echo "borgmatic_archive_days $days"
        } >> "$tmp"
      fi
      if [ -n "$weeks" ]; then
        {
          echo '# HELP borgmatic_archive_weeks Number of distinct ISO weeks that hold borgmatic archives.'
          echo '# TYPE borgmatic_archive_weeks gauge'
          echo "borgmatic_archive_weeks $weeks"
        } >> "$tmp"
      fi
      if [ -n "$months" ]; then
        {
          echo '# HELP borgmatic_archive_months Number of distinct months that hold borgmatic archives.'
          echo '# TYPE borgmatic_archive_months gauge'
          echo "borgmatic_archive_months $months"
        } >> "$tmp"
      fi
      if [ -n "$years" ]; then
        {
          echo '# HELP borgmatic_archive_years Number of distinct years that hold borgmatic archives.'
          echo '# TYPE borgmatic_archive_years gauge'
          echo "borgmatic_archive_years $years"
        } >> "$tmp"
      fi
      if [ -n "$total" ]; then
        {
          echo '# HELP borgmatic_repository_archives Number of archives in the repository, including non-borgmatic prefixes.'
          echo '# TYPE borgmatic_repository_archives gauge'
          echo "borgmatic_repository_archives $total"
        } >> "$tmp"
      fi
      if [ -n "$count" ]; then
        {
          echo '# HELP borgmatic_archives Number of borgmatic archives in the repository.'
          echo '# TYPE borgmatic_archives gauge'
          echo "borgmatic_archives $count"
        } >> "$tmp"
      fi
      if [ -n "$check_metrics" ]; then
        {
          echo '# HELP borgmatic_check_last_success Unix time each check type last passed.'
          echo '# TYPE borgmatic_check_last_success gauge'
          printf '%s\n' "$check_metrics"
        } >> "$tmp"
      fi
      if [ -n "$spot_count" ]; then
        {
          echo '# HELP borgmatic_spot_check_file_count_delta_percent File count delta of the most recent spot check.'
          echo '# TYPE borgmatic_spot_check_file_count_delta_percent gauge'
          echo "borgmatic_spot_check_file_count_delta_percent $spot_count"
        } >> "$tmp"
      fi
      if [ -n "$spot_data" ]; then
        {
          echo '# HELP borgmatic_spot_check_file_data_delta_percent File data delta of the most recent spot check.'
          echo '# TYPE borgmatic_spot_check_file_data_delta_percent gauge'
          echo "borgmatic_spot_check_file_data_delta_percent $spot_data"
        } >> "$tmp"
      fi
      mv -f "$tmp" "$out"
    '';
  };
in
{
  services.borgmatic = {
    enable = true;
    settings = {
      source_directories = [
        "/home"
        "/etc"
        "/root"
        "/var"
      ];

      repositories = [
        {
          path = "/run/media/daniel/stb/repo";
          label = "local";
        }
      ];

      exclude_patterns = [
        "/home/*/.cache"
        "*/steamapps"
        "/home/*/.local/share/Steam/steamrt64"
        "/home/*/.local/share/Steam/steamrt32"
        "/home/*/.local/share/Steam/ubuntu12_32"
        "/var/lib/containers/storage"
        "/home/*/.local/share/containers/storage"
        "/home/*/.local/share/Trash"
        "/home/*/.config/Code/Cache"
        "/home/*/.config/Code/CachedData"
        "/home/*/.config/Code/CachedExtensionVSIXs"
        "/home/*/.config/Code/WebStorage"
        "/home/*/.config/Code/GPUCache"
        "/home/*/.config/discord/Cache"
        "/home/*/mnt"
        "/home/*/go/pkg"
      ];
      exclude_caches = true;

      compression = "zstd,7";
      recompress = "if-different";
      retries = 3;

      archive_name_format = "borgmatic_{hostname}_{now:%Y-%m-%dT%H:%M:%S.%f}";

      keep_within = "24H";
      keep_daily = 14;
      keep_weekly = 10;
      keep_monthly = 12;
      keep_yearly = 4;

      statistics = true;

      checks = [
        {
          name = "archives";
          frequency = "1 days";
        }
        {
          name = "repository";
          frequency = "1 month";
          only_run_on = [ "Saturday" ];
        }
        {
          name = "spot";
          count_tolerance_percentage = 0.1;
          data_sample_percentage = 5;
          data_tolerance_percentage = 1;
          xxh64sum_command = "${pkgs.xxhash}/bin/xxhsum";
          frequency = "2 month";
          only_run_on = [ "Sunday" ];
        }
        {
          name = "extract";
          frequency = "1 year";
          only_run_on = [ "Sunday" ];
        }
        {
          name = "data";
          frequency = "1 year";
          only_run_on = [ "Saturday" ];
        }
      ];

      commands = [
        {
          after = "repository";
          run = [ "${writeSuccessMetric}/bin/borgmatic-write-success-metric" ];
        }
      ];

      uptime_kuma = {
        push_url = "https://uptime.lc.brotherwolf.ca/api/push/\${KUMA_PUSH_TOKEN}";
      };
    };
  };

  age.secrets.borgmatic-env = {
    file = secretsDir + /borgmatic-env.age;
    owner = "root";
    group = "root";
    mode = "0400";
  };

  systemd.services.borgmatic.serviceConfig = {
    ReadWritePaths = [ "/run/media/daniel/stb" ];
    EnvironmentFile = [ config.age.secrets.borgmatic-env.path ];
  };

  services.prometheus.exporters.node = {
    enabledCollectors = [ "textfile" ];
    extraFlags = [ "--collector.textfile.directory=/var/lib/borgmatic" ];
  };
}
