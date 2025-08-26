#!/bin/bash

# Enterprise Kibana Dashboard Import Script
# This script imports pre-built dashboards and visualizations

set -euo pipefail

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Logging functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
}

# Configuration
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(dirname "$SCRIPT_DIR")"
DASHBOARDS_DIR="$PROJECT_ROOT/dashboards"
ENV_FILE="$PROJECT_ROOT/.env"

# Source environment variables
if [[ -f "$ENV_FILE" ]]; then
    set -a
    source "$ENV_FILE"
    set +a
fi

# Default values
ELASTIC_PASSWORD="${ELASTIC_PASSWORD:-changeme}"
KIBANA_URL="https://localhost:5601"
ELASTICSEARCH_URL="https://localhost:9200"

# Check prerequisites
check_prerequisites() {
    log_info "Checking prerequisites..."
    
    # Check if curl is available
    if ! command -v curl &> /dev/null; then
        log_error "curl is not installed. Please install curl first."
        exit 1
    fi
    
    # Check if jq is available
    if ! command -v jq &> /dev/null; then
        log_warning "jq is not installed. JSON processing will be limited."
        JQ_AVAILABLE=false
    else
        JQ_AVAILABLE=true
    fi
    
    log_success "Prerequisites check passed"
}

# Wait for Kibana to be ready
wait_for_kibana() {
    log_info "Waiting for Kibana to be ready..."
    
    local max_attempts=30
    local attempt=1
    
    while [[ $attempt -le $max_attempts ]]; do
        if curl -s -k -f "$KIBANA_URL/api/status" &> /dev/null; then
            log_success "Kibana is ready"
            return 0
        fi
        
        log_info "Kibana not ready yet, attempt $attempt/$max_attempts"
        sleep 10
        ((attempt++))
    done
    
    log_error "Kibana failed to become ready after $max_attempts attempts"
    return 1
}

# Create index patterns
create_index_patterns() {
    log_info "Creating index patterns..."
    
    local patterns=(
        "metricbeat-*"
        "filebeat-*"
        "heartbeat-*"
        "apm-*"
        "logstash-*"
        "kibana-*"
    )
    
    for pattern in "${patterns[@]}"; do
        log_info "Creating index pattern: $pattern"
        
        # Check if pattern already exists
        if curl -s -k -u "elastic:$ELASTIC_PASSWORD" "$ELASTICSEARCH_URL/.kibana/_search" \
            -H "Content-Type: application/json" \
            -d "{\"query\":{\"term\":{\"index-pattern.title\":\"$pattern\"}}}" | \
            grep -q "\"total\":{\"value\":0}"; then
            
            log_info "Index pattern $pattern already exists, skipping..."
            continue
        fi
        
        # Create index pattern
        local response=$(curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
            -X POST "$KIBANA_URL/api/index_patterns/index_pattern" \
            -H "Content-Type: application/json" \
            -H "kbn-xsrf: true" \
            -d "{
                \"index_pattern\": {
                    \"title\": \"$pattern\",
                    \"timeFieldName\": \"@timestamp\"
                }
            }")
        
        if [[ $? -eq 0 ]]; then
            log_success "Created index pattern: $pattern"
        else
            log_warning "Failed to create index pattern: $pattern"
        fi
    done
}

# Import visualizations
import_visualizations() {
    log_info "Importing visualizations..."
    
    local viz_dir="$DASHBOARDS_DIR/visualizations"
    
    if [[ ! -d "$viz_dir" ]]; then
        log_warning "Visualizations directory not found: $viz_dir"
        return 0
    fi
    
    # Find all visualization JSON files
    local viz_files=($(find "$viz_dir" -name "*.json" -type f))
    
    if [[ ${#viz_files[@]} -eq 0 ]]; then
        log_info "No visualization files found to import"
        return 0
    fi
    
    for viz_file in "${viz_files[@]}"; do
        local viz_name=$(basename "$viz_file" .json)
        log_info "Importing visualization: $viz_name"
        
        # Import visualization
        local response=$(curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
            -X POST "$KIBANA_URL/api/kibana/dashboards/import" \
            -H "Content-Type: application/json" \
            -H "kbn-xsrf: true" \
            -d @ "$viz_file")
        
        if [[ $? -eq 0 ]]; then
            log_success "Imported visualization: $viz_name"
        else
            log_warning "Failed to import visualization: $viz_name"
        fi
    done
}

# Import dashboards
import_dashboards() {
    log_info "Importing dashboards..."
    
    local dashboard_dir="$DASHBOARDS_DIR/dashboards"
    
    if [[ ! -d "$dashboard_dir" ]]; then
        log_warning "Dashboards directory not found: $dashboard_dir"
        return 0
    fi
    
    # Find all dashboard JSON files
    local dashboard_files=($(find "$dashboard_dir" -name "*.json" -type f))
    
    if [[ ${#dashboard_files[@]} -eq 0 ]]; then
        log_info "No dashboard files found to import"
        return 0
    fi
    
    for dashboard_file in "${dashboard_files[@]}"; do
        local dashboard_name=$(basename "$dashboard_file" .json)
        log_info "Importing dashboard: $dashboard_name"
        
        # Import dashboard
        local response=$(curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
            -X POST "$KIBANA_URL/api/kibana/dashboards/import" \
            -H "Content-Type: application/json" \
            -H "kbn-xsrf: true" \
            -d @ "$dashboard_file")
        
        if [[ $? -eq 0 ]]; then
            log_success "Imported dashboard: $dashboard_name"
        else
            log_warning "Failed to import dashboard: $dashboard_name"
        fi
    done
}

# Create sample dashboards if none exist
create_sample_dashboards() {
    log_info "Creating sample dashboards..."
    
    # Check if any dashboards exist
    local dashboard_count=$(curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
        "$KIBANA_URL/api/saved_objects/_find?type=dashboard" | \
        jq -r '.total' 2>/dev/null || echo "0")
    
    if [[ "$dashboard_count" -gt 0 ]]; then
        log_info "Dashboards already exist, skipping sample creation"
        return 0
    fi
    
    # Create Infrastructure Health Dashboard
    create_infrastructure_dashboard
    
    # Create APM Dashboard
    create_apm_dashboard
    
    # Create Security Dashboard
    create_security_dashboard
    
    log_success "Sample dashboards created"
}

# Create Infrastructure Health Dashboard
create_infrastructure_dashboard() {
    log_info "Creating Infrastructure Health Dashboard..."
    
    local dashboard_data='{
        "version": "8.11.0",
        "objects": [
            {
                "id": "infrastructure-health",
                "type": "dashboard",
                "attributes": {
                    "title": "Infrastructure Health Dashboard",
                    "description": "Real-time monitoring of server health and performance",
                    "hits": 0,
                    "columns": ["_source"],
                    "sort": [["@timestamp", "desc"]],
                    "kibanaSavedObjectMeta": {
                        "searchSourceJSON": "{\"query\":{\"query\":\"\",\"language\":\"kuery\"},\"filter\":[]}"
                    }
                },
                "references": [],
                "migrationVersion": {
                    "dashboard": "8.0.0"
                },
                "coreMigrationVersion": "8.0.0"
            }
        ]
    }'
    
    echo "$dashboard_data" > "$DASHBOARDS_DIR/dashboards/infrastructure-health.json"
    
    # Import the dashboard
    curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
        -X POST "$KIBANA_URL/api/kibana/dashboards/import" \
        -H "Content-Type: application/json" \
        -H "kbn-xsrf: true" \
        -d "$dashboard_data"
    
    log_success "Infrastructure Health Dashboard created"
}

# Create APM Dashboard
create_apm_dashboard() {
    log_info "Creating APM Dashboard..."
    
    local dashboard_data='{
        "version": "8.11.0",
        "objects": [
            {
                "id": "apm-overview",
                "type": "dashboard",
                "attributes": {
                    "title": "Application Performance Monitoring",
                    "description": "Monitor application performance and user experience",
                    "hits": 0,
                    "columns": ["_source"],
                    "sort": [["@timestamp", "desc"]],
                    "kibanaSavedObjectMeta": {
                        "searchSourceJSON": "{\"query\":{\"query\":\"\",\"language\":\"kuery\"},\"filter\":[]}"
                    }
                },
                "references": [],
                "migrationVersion": {
                    "dashboard": "8.0.0"
                },
                "coreMigrationVersion": "8.0.0"
            }
        ]
    }'
    
    echo "$dashboard_data" > "$DASHBOARDS_DIR/dashboards/apm-overview.json"
    
    # Import the dashboard
    curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
        -X POST "$KIBANA_URL/api/kibana/dashboards/import" \
        -H "Content-Type: application/json" \
        -H "kbn-xsrf: true" \
        -d "$dashboard_data"
    
    log_success "APM Dashboard created"
}

# Create Security Dashboard
create_security_dashboard() {
    log_info "Creating Security Dashboard..."
    
    local dashboard_data='{
        "version": "8.11.0",
        "objects": [
            {
                "id": "security-analytics",
                "type": "dashboard",
                "attributes": {
                    "title": "Security Analytics Dashboard",
                    "description": "Monitor security events and threats",
                    "hits": 0,
                    "columns": ["_source"],
                    "sort": [["@timestamp", "desc"]],
                    "kibanaSavedObjectMeta": {
                        "searchSourceJSON": "{\"query\":{\"query\":\"\",\"language\":\"kuery\"},\"filter\":[]}"
                    }
                },
                "references": [],
                "migrationVersion": {
                    "dashboard": "8.0.0"
                },
                "coreMigrationVersion": "8.0.0"
            }
        ]
    }'
    
    echo "$dashboard_data" > "$DASHBOARDS_DIR/dashboards/security-analytics.json"
    
    # Import the dashboard
    curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
        -X POST "$KIBANA_URL/api/kibana/dashboards/import" \
        -H "Content-Type: application/json" \
        -H "kbn-xsrf: true" \
        -d "$dashboard_data"
    
    log_success "Security Dashboard created"
}

# Configure default settings
configure_defaults() {
    log_info "Configuring default settings..."
    
    # Set default index pattern
    curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
        -X POST "$KIBANA_URL/api/kibana/settings" \
        -H "Content-Type: application/json" \
        -H "kbn-xsrf: true" \
        -d '{
            "changes": {
                "defaultIndex": "metricbeat-*"
            }
        }'
    
    # Configure time picker
    curl -s -k -u "elastic:$ELASTIC_PASSWORD" \
        -X POST "$KIBANA_URL/api/kibana/settings" \
        -H "Content-Type: application/json" \
        -H "kbn-xsrf: true" \
        -d '{
            "changes": {
                "timepicker:quickRanges": "[{\"from\":\"now-15m\",\"to\":\"now\",\"display\":\"Last 15 minutes\",\"section\":0},{\"from\":\"now-1h\",\"to\":\"now\",\"display\":\"Last 1 hour\",\"section\":0},{\"from\":\"now-24h\",\"to\":\"now\",\"display\":\"Last 24 hours\",\"section\":0},{\"from\":\"now-7d\",\"to\":\"now\",\"display\":\"Last 7 days\",\"section\":0}]"
            }
        }'
    
    log_success "Default settings configured"
}

# Display import summary
display_summary() {
    log_success "Dashboard import completed successfully!"
    echo
    echo "Imported Components:"
    echo "===================="
    echo "✓ Index Patterns"
    echo "✓ Sample Dashboards"
    echo "✓ Default Settings"
    echo
    echo "Access Your Dashboards:"
    echo "======================="
    echo "Kibana URL: $KIBANA_URL"
    echo "Username: elastic"
    echo "Password: $ELASTIC_PASSWORD"
    echo
    echo "Next Steps:"
    echo "==========="
    echo "1. Access Kibana at $KIBANA_URL"
    echo "2. Navigate to Dashboard to view imported dashboards"
    echo "3. Load sample data: ./scripts/load-sample-data.sh"
    echo "4. Configure monitoring: ./scripts/configure-monitoring.sh"
}

# Main execution
main() {
    log_info "Starting dashboard import process..."
    
    check_prerequisites
    wait_for_kibana
    create_index_patterns
    create_sample_dashboards
    configure_defaults
    display_summary
    
    log_success "Dashboard import completed successfully!"
}

# Run main function
main "$@"
