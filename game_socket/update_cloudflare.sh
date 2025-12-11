#!/bin/bash

# Cloudflare IP Update Script for Nginx
# This script updates ./cloudflare.conf with current Cloudflare IP ranges
# Can run with or without Docker running

set -e

# Configuration
CLOUDFLARE_CONF="./cloudflare.conf"
TEMP_CONF="/tmp/cloudflare.conf.tmp"
BACKUP_CONF="./backups/cloudflare.conf.backup.$(date +%Y%m%d_%H%M%S)"
LOG_FILE="./logs/cloudflare_update.log"

# Logging function
log() {
    local message="[$(date '+%Y-%m-%d %H:%M:%S')] $1"
    echo "$message"
    echo "$message" >> "$LOG_FILE" 2>/dev/null || true
}

# Function to check if docker is running and nginx container exists
check_docker_nginx() {
    if command -v docker >/dev/null 2>&1 && docker info >/dev/null 2>&1; then
        # Docker is running, check for nginx container
        NGINX_CONTAINER=$(docker ps --format "table {{.Names}}" | grep -i nginx | head -n1 || true)
        if [ -n "$NGINX_CONTAINER" ]; then
            echo "$NGINX_CONTAINER"
            return 0
        fi
    fi
    return 1
}

# Function to reload nginx configuration
reload_nginx() {
    local nginx_container="$1"

    if [ -n "$nginx_container" ]; then
        log "Reloading Nginx in Docker container: $nginx_container"
        if docker exec "$nginx_container" nginx -t; then
            docker exec "$nginx_container" nginx -s reload
            log "Nginx configuration reloaded successfully in container"
        else
            log "ERROR: Nginx configuration test failed in container"
            return 1
        fi
    else
        log "Docker not running or Nginx container not found. Skipping Nginx reload."
        log "You'll need to reload Nginx manually when Docker starts."
    fi
}

# Function to fetch Cloudflare IPs
fetch_cloudflare_ips() {
    log "Fetching Cloudflare IP ranges..."

    # Fetch IPv4 and IPv6 ranges
    IPV4_RANGES=$(curl -s https://www.cloudflare.com/ips-v4/ || { log "ERROR: Failed to fetch IPv4 ranges"; exit 1; })
    IPV6_RANGES=$(curl -s https://www.cloudflare.com/ips-v6/ || { log "ERROR: Failed to fetch IPv6 ranges"; exit 1; })

    # Validate that we got some data
    if [ -z "$IPV4_RANGES" ] || [ -z "$IPV6_RANGES" ]; then
        log "ERROR: Empty response from Cloudflare IP endpoints"
        exit 1
    fi

    log "Successfully fetched $(echo "$IPV4_RANGES" | wc -l) IPv4 ranges and $(echo "$IPV6_RANGES" | wc -l) IPv6 ranges"
}

# Function to generate new configuration
generate_config() {
    log "Generating new Cloudflare configuration..."

    # Detect existing configuration first
    local has_commented_cf=""
    local active_header=""
    local recursive_setting=""

    if [ -f "$CLOUDFLARE_CONF" ]; then
        # Check for commented CF-Connecting-IP line
        if grep -q "^#real_ip_header[[:space:]]*CF-Connecting-IP" "$CLOUDFLARE_CONF"; then
            has_commented_cf="yes"
        fi

        # Extract current active real_ip_header setting (uncommented line)
        active_header=$(grep -v "^#" "$CLOUDFLARE_CONF" | grep "real_ip_header" | head -n1 | sed 's/.*real_ip_header[[:space:]]*\([^;]*\).*/\1/' | xargs)

        # Check for real_ip_recursive setting
        if grep -q "real_ip_recursive[[:space:]]*on" "$CLOUDFLARE_CONF"; then
            recursive_setting="on"
        fi
    fi

    # Set defaults if nothing found
    if [ -z "$active_header" ]; then
        active_header="X-Forwarded-For"
    fi

    log "Detected configuration:"
    log "  - Commented CF-Connecting-IP: ${has_commented_cf:-no}"
    log "  - Active header: $active_header"
    log "  - Recursive setting: ${recursive_setting:-off}"

    cat > "$TEMP_CONF" << 'EOF'
# CloudFlare real IP configuration
# Auto-generated from https://www.cloudflare.com/ips-v4 and https://www.cloudflare.com/ips-v6
# Last updated: DATE_PLACEHOLDER
EOF

    # Add IPv4 ranges
    echo "# - IPv4 (https://www.cloudflare.com/ips-v4)" >> "$TEMP_CONF"
    echo "$IPV4_RANGES" | while read -r ip; do
        [ -n "$ip" ] && echo "set_real_ip_from $ip;" >> "$TEMP_CONF"
    done

    echo "# - IPv6 (https://www.cloudflare.com/ips-v6)" >> "$TEMP_CONF"

    # Add IPv6 ranges
    echo "$IPV6_RANGES" | while read -r ip; do
        [ -n "$ip" ] && echo "set_real_ip_from $ip;" >> "$TEMP_CONF"
    done

    # Add header configuration based on existing settings
    if [ "$has_commented_cf" = "yes" ]; then
        echo "#real_ip_header CF-Connecting-IP;" >> "$TEMP_CONF"
    fi

    echo "real_ip_header    $active_header;" >> "$TEMP_CONF"

    if [ "$recursive_setting" = "on" ]; then
        echo "real_ip_recursive on;" >> "$TEMP_CONF"
    fi

    # Replace date placeholder
    sed -i "s/DATE_PLACEHOLDER/$(date '+%Y-%m-%d %H:%M:%S UTC')/" "$TEMP_CONF"

    log "Configuration generated with header: $active_header"
    if [ "$recursive_setting" = "on" ]; then
        log "Preserved real_ip_recursive: on"
    fi
    if [ "$has_commented_cf" = "yes" ]; then
        log "Preserved commented CF-Connecting-IP line"
    fi
}

# Function to validate new configuration
validate_config() {
    log "Validating new configuration..."

    # Basic validation - check if file has content and required directives
    if [ ! -s "$TEMP_CONF" ]; then
        log "ERROR: Generated configuration is empty"
        return 1
    fi

    if ! grep -q "set_real_ip_from" "$TEMP_CONF"; then
        log "ERROR: No set_real_ip_from directives found in configuration"
        return 1
    fi

    if ! grep -q "real_ip_header" "$TEMP_CONF"; then
        log "ERROR: No real_ip_header directive found in configuration"
        return 1
    fi

    log "Configuration validation passed"
    return 0
}

# Function to backup and update configuration
update_config() {
    log "Updating Cloudflare configuration..."

    # Create backup if original file exists
    if [ -f "$CLOUDFLARE_CONF" ]; then
        # Create backups directory if it doesn't exist
        mkdir -p "./backups"

        cp "$CLOUDFLARE_CONF" "$BACKUP_CONF"
        log "Backup created: $BACKUP_CONF"
    fi

    # Move new configuration into place
    mv "$TEMP_CONF" "$CLOUDFLARE_CONF"

    # Set appropriate permissions
    chmod 644 "$CLOUDFLARE_CONF"

    log "Configuration updated successfully"
}

# Main execution
main() {
    log "Starting Cloudflare IP update process..."

    # Create logs directory if it doesn't exist
    mkdir -p "./logs"

    # Set up log file in logs directory
    LOG_FILE="./logs/cloudflare_update.log"

    # Ensure log file exists and is writable
    if ! touch "$LOG_FILE" 2>/dev/null; then
        echo "ERROR: Cannot create log file in ./logs directory"
        exit 1
    fi

    log "Using log file: $LOG_FILE"

    # Check for required commands
    for cmd in curl; do
        if ! command -v "$cmd" >/dev/null 2>&1; then
            log "ERROR: Required command '$cmd' not found"
            exit 1
        fi
    done

    # Fetch new IP ranges
    fetch_cloudflare_ips

    # Generate new configuration
    generate_config

    # Validate new configuration
    if ! validate_config; then
        log "ERROR: Configuration validation failed"
        rm -f "$TEMP_CONF"
        exit 1
    fi

    # Update configuration
    update_config

    # Check Docker and reload Nginx if possible
    if NGINX_CONTAINER=$(check_docker_nginx); then
        reload_nginx "$NGINX_CONTAINER"
    else
        log "Docker/Nginx container not available - configuration updated but not reloaded"
        log "Remember to reload Nginx when your Docker container is running:"
        log "  docker exec <nginx-container> nginx -s reload"
    fi

    # Cleanup
    rm -f "$TEMP_CONF"

    log "Cloudflare IP update process completed successfully"
    log "Configuration file: $CLOUDFLARE_CONF"
    log "Backup file: $BACKUP_CONF"
}

# Show usage information
show_usage() {
    cat << EOF
Usage: $0 [OPTIONS]

Updates Cloudflare IP ranges in ./cloudflare.conf for Nginx

OPTIONS:
    -h, --help          Show this help message
    -v, --verbose       Show verbose output
    --dry-run          Show what would be updated without making changes
    --config FILE      Specify custom config file path (default: ./cloudflare.conf)

Examples:
    $0                  # Update with default settings
    $0 --config /etc/nginx/conf.d/cloudflare.conf
    $0 --dry-run        # Preview changes without updating

EOF
}

# Handle command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--help)
            show_usage
            exit 0
            ;;
        -v|--verbose)
            set -x
            shift
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        --config)
            CLOUDFLARE_CONF="$2"
            shift 2
            ;;
        *)
            log "ERROR: Unknown option $1"
            show_usage
            exit 1
            ;;
    esac
done

# Handle dry run
if [ "${DRY_RUN:-0}" = "1" ]; then
    log "DRY RUN MODE - No changes will be made"
    fetch_cloudflare_ips
    generate_config
    echo "Would update: $CLOUDFLARE_CONF"
    echo "Generated configuration preview:"
    echo "================================"
    cat "$TEMP_CONF"
    rm -f "$TEMP_CONF"
    exit 0
fi

# Run main function
main "$@"