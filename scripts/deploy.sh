#!/bin/bash

# Enterprise Kibana Deployment Script
# This script handles deployment to different environments with validation and rollback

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
ENV_FILE="$PROJECT_ROOT/.env"
BACKUP_DIR="$PROJECT_ROOT/backups"
LOG_DIR="$PROJECT_ROOT/logs"

# Default values
ENVIRONMENT="development"
DRY_RUN=false
FORCE=false
ROLLBACK=false
BACKUP_BEFORE_DEPLOY=true

# Parse command line arguments
parse_arguments() {
    while [[ $# -gt 0 ]]; do
        case $1 in
            -e|--environment)
                ENVIRONMENT="$2"
                shift 2
                ;;
            --dry-run)
                DRY_RUN=true
                shift
                ;;
            --force)
                FORCE=true
                shift
                ;;
            --rollback)
                ROLLBACK=true
                shift
                ;;
            --no-backup)
                BACKUP_BEFORE_DEPLOY=false
                shift
                ;;
            -h|--help)
                show_help
                exit 0
                ;;
            *)
                log_error "Unknown option: $1"
                show_help
                exit 1
                ;;
        esac
    done
}

# Show help information
show_help() {
    cat << EOF
Enterprise Kibana Deployment Script

Usage: $0 [OPTIONS]

Options:
    -e, --environment ENV    Target environment (development|staging|production)
    --dry-run               Show what would be deployed without actually deploying
    --force                 Force deployment even if validation fails
    --rollback              Rollback to previous version
    --no-backup            Skip backup before deployment
    -h, --help             Show this help message

Environments:
    development    Development environment with minimal resources
    staging       Staging environment for testing
    production    Production environment with full resources

Examples:
    $0 -e development
    $0 -e staging --dry-run
    $0 -e production --force
    $0 --rollback

EOF
}

# Validate environment
validate_environment() {
    local valid_environments=("development" "staging" "production")
    
    if [[ ! " ${valid_environments[@]} " =~ " ${ENVIRONMENT} " ]]; then
        log_error "Invalid environment: $ENVIRONMENT"
        log_error "Valid environments: ${valid_environments[*]}"
        exit 1
    fi
    
    log_info "Target environment: $ENVIRONMENT"
}

# Check prerequisites
check_prerequisites() {
    log_info "Checking deployment prerequisites..."
    
    # Check if running as root
    if [[ $EUID -eq 0 ]]; then
        log_error "This script should not be run as root"
        exit 1
    fi
    
    # Check Docker
    if ! command -v docker &> /dev/null; then
        log_error "Docker is not installed"
        exit 1
    fi
    
    # Check Docker Compose
    if ! command -v docker-compose &> /dev/null; then
        log_error "Docker Compose is not installed"
        exit 1
    fi
    
    # Check if Docker daemon is running
    if ! docker info &> /dev/null; then
        log_error "Docker daemon is not running"
        exit 1
    fi
    
    # Check environment file
    if [[ ! -f "$ENV_FILE" ]]; then
        log_error "Environment file not found: $ENV_FILE"
        log_error "Please run setup.sh first or create .env file"
        exit 1
    fi
    
    # Source environment variables
    set -a
    source "$ENV_FILE"
    set +a
    
    log_success "Prerequisites check passed"
}

# Create backup
create_backup() {
    if [[ "$BACKUP_BEFORE_DEPLOY" == "false" ]]; then
        log_warning "Skipping backup as requested"
        return 0
    fi
    
    log_info "Creating backup before deployment..."
    
    local timestamp=$(date +"%Y%m%d_%H%M%S")
    local backup_name="backup_${ENVIRONMENT}_${timestamp}"
    local backup_path="$BACKUP_DIR/$backup_name"
    
    # Create backup directory
    mkdir -p "$backup_path"
    
    # Backup configuration files
    if [[ -d "$PROJECT_ROOT/config" ]]; then
        cp -r "$PROJECT_ROOT/config" "$backup_path/"
    fi
    
    # Backup dashboards
    if [[ -d "$PROJECT_ROOT/dashboards" ]]; then
        cp -r "$PROJECT_ROOT/dashboards" "$backup_path/"
    fi
    
    # Backup environment file
    cp "$ENV_FILE" "$backup_path/"
    
    # Create backup manifest
    cat > "$backup_path/backup_manifest.txt" << EOF
Backup Information
=================
Environment: $ENVIRONMENT
Timestamp: $timestamp
Backup Path: $backup_path
Created By: $(whoami)
Host: $(hostname)

Contents:
- Configuration files
- Dashboard definitions
- Environment variables
EOF
    
    log_success "Backup created: $backup_path"
    
    # Store backup path for potential rollback
    echo "$backup_path" > "$PROJECT_ROOT/.last_backup"
}

# Validate deployment configuration
validate_deployment() {
    log_info "Validating deployment configuration..."
    
    # Check Docker Compose files
    local compose_file="$PROJECT_ROOT/docker-compose.yml"
    local env_compose_file="$PROJECT_ROOT/docker-compose.${ENVIRONMENT}.yml"
    
    if [[ ! -f "$compose_file" ]]; then
        log_error "Main Docker Compose file not found: $compose_file"
        exit 1
    fi
    
    # Validate Docker Compose syntax
    log_info "Validating Docker Compose syntax..."
    if ! docker-compose -f "$compose_file" config &> /dev/null; then
        log_error "Invalid Docker Compose configuration"
        exit 1
    fi
    
    # Check environment-specific overrides
    if [[ -f "$env_compose_file" ]]; then
        log_info "Found environment-specific overrides: $env_compose_file"
        if ! docker-compose -f "$compose_file" -f "$env_compose_file" config &> /dev/null; then
            log_error "Invalid environment-specific Docker Compose configuration"
            exit 1
        fi
    fi
    
    # Validate environment variables
    log_info "Validating environment variables..."
    local required_vars=("ELASTIC_PASSWORD" "ELASTIC_CLUSTER_NAME")
    
    for var in "${required_vars[@]}"; do
        if [[ -z "${!var:-}" ]]; then
            log_error "Required environment variable not set: $var"
            exit 1
        fi
    done
    
    log_success "Deployment validation passed"
}

# Pre-deployment checks
pre_deployment_checks() {
    log_info "Running pre-deployment checks..."
    
    # Check available disk space
    local available_space=$(df -BG "$PROJECT_ROOT" | awk 'NR==2 {print $4}' | sed 's/G//')
    if [[ $available_space -lt 10 ]]; then
        log_warning "Low disk space available: ${available_space}G"
        if [[ "$FORCE" != "true" ]]; then
            log_error "Insufficient disk space for deployment"
            exit 1
        fi
    fi
    
    # Check available memory
    local available_memory=$(free -g | awk 'NR==2 {print $7}')
    if [[ $available_memory -lt 4 ]]; then
        log_warning "Low memory available: ${available_memory}G"
        if [[ "$FORCE" != "true" ]]; then
            log_error "Insufficient memory for deployment"
            exit 1
        fi
    fi
    
    # Check if services are already running
    if docker-compose ps | grep -q "Up"; then
        log_warning "Some services are already running"
        if [[ "$FORCE" != "true" ]]; then
            log_error "Services are already running. Use --force to override"
            exit 1
        fi
    fi
    
    log_success "Pre-deployment checks passed"
}

# Deploy services
deploy_services() {
    log_info "Deploying services to $ENVIRONMENT environment..."
    
    local compose_file="$PROJECT_ROOT/docker-compose.yml"
    local env_compose_file="$PROJECT_ROOT/docker-compose.${ENVIRONMENT}.yml"
    
    if [[ "$DRY_RUN" == "true" ]]; then
        log_info "DRY RUN: Would deploy with following configuration:"
        docker-compose -f "$compose_file" -f "$env_compose_file" config
        return 0
    fi
    
    # Pull latest images
    log_info "Pulling latest Docker images..."
    docker-compose -f "$compose_file" -f "$env_compose_file" pull
    
    # Start services
    log_info "Starting services..."
    docker-compose -f "$compose_file" -f "$env_compose_file" up -d
    
    # Wait for services to be ready
    log_info "Waiting for services to be ready..."
    sleep 30
    
    # Check service health
    check_service_health
}

# Check service health
check_service_health() {
    log_info "Checking service health..."
    
    local max_attempts=30
    local attempt=1
    
    while [[ $attempt -le $max_attempts ]]; do
        log_info "Health check attempt $attempt/$max_attempts"
        
        # Check Elasticsearch
        if curl -s -k -u "elastic:${ELASTIC_PASSWORD}" "https://localhost:9200/_cluster/health" &> /dev/null; then
            log_success "Elasticsearch is healthy"
        else
            log_warning "Elasticsearch not ready yet, waiting..."
            sleep 10
            ((attempt++))
            continue
        fi
        
        # Check Kibana
        if curl -s -k -f "https://localhost:5601/api/status" &> /dev/null; then
            log_success "Kibana is healthy"
        else
            log_warning "Kibana not ready yet, waiting..."
            sleep 10
            ((attempt++))
            continue
        fi
        
        # Check Logstash
        if curl -s -f "http://localhost:9600" &> /dev/null; then
            log_success "Logstash is healthy"
        else
            log_warning "Logstash not ready yet, waiting..."
            sleep 10
            ((attempt++))
            continue
        fi
        
        log_success "All services are healthy!"
        return 0
    done
    
    log_error "Services failed to become healthy after $max_attempts attempts"
    return 1
}

# Post-deployment tasks
post_deployment_tasks() {
    log_info "Running post-deployment tasks..."
    
    # Import dashboards
    if [[ -f "$PROJECT_ROOT/scripts/import-dashboards.sh" ]]; then
        log_info "Importing dashboards..."
        "$PROJECT_ROOT/scripts/import-dashboards.sh"
    fi
    
    # Configure monitoring
    if [[ -f "$PROJECT_ROOT/scripts/configure-monitoring.sh" ]]; then
        log_info "Configuring monitoring..."
        "$PROJECT_ROOT/scripts/configure-monitoring.sh"
    fi
    
    # Run smoke tests
    if [[ -f "$PROJECT_ROOT/scripts/smoke-tests.sh" ]]; then
        log_info "Running smoke tests..."
        "$PROJECT_ROOT/scripts/smoke-tests.sh"
    fi
    
    log_success "Post-deployment tasks completed"
}

# Rollback deployment
rollback_deployment() {
    log_info "Rolling back deployment..."
    
    local backup_file="$PROJECT_ROOT/.last_backup"
    if [[ ! -f "$backup_file" ]]; then
        log_error "No backup information found for rollback"
        exit 1
    fi
    
    local backup_path=$(cat "$backup_file")
    if [[ ! -d "$backup_path" ]]; then
        log_error "Backup directory not found: $backup_path"
        exit 1
    fi
    
    log_info "Rolling back to backup: $backup_path"
    
    # Stop services
    docker-compose down
    
    # Restore configuration
    if [[ -d "$backup_path/config" ]]; then
        rm -rf "$PROJECT_ROOT/config"
        cp -r "$backup_path/config" "$PROJECT_ROOT/"
    fi
    
    # Restore dashboards
    if [[ -d "$backup_path/dashboards" ]]; then
        rm -rf "$PROJECT_ROOT/dashboards"
        cp -r "$backup_path/dashboards" "$PROJECT_ROOT/"
    fi
    
    # Restore environment file
    cp "$backup_path/.env" "$ENV_FILE"
    
    # Restart services
    docker-compose up -d
    
    log_success "Rollback completed successfully"
}

# Generate deployment report
generate_deployment_report() {
    log_info "Generating deployment report..."
    
    local timestamp=$(date +"%Y%m%d_%H%M%S")
    local report_file="$LOG_DIR/deployment_report_${ENVIRONMENT}_${timestamp}.txt"
    
    mkdir -p "$LOG_DIR"
    
    cat > "$report_file" << EOF
Enterprise Kibana Deployment Report
==================================
Environment: $ENVIRONMENT
Deployment Time: $(date)
Deployed By: $(whoami)
Host: $(hostname)

Service Status:
$(docker-compose ps)

Health Check Results:
$(curl -s -k -u "elastic:${ELASTIC_PASSWORD}" "https://localhost:9200/_cluster/health" 2>/dev/null || echo "Health check failed")

Resource Usage:
$(docker stats --no-stream --format "table {{.Container}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.NetIO}}")

EOF
    
    log_success "Deployment report generated: $report_file"
}

# Main deployment function
main_deployment() {
    log_info "Starting deployment to $ENVIRONMENT environment..."
    
    validate_environment
    check_prerequisites
    validate_deployment
    pre_deployment_checks
    
    if [[ "$ROLLBACK" == "true" ]]; then
        rollback_deployment
        return 0
    fi
    
    create_backup
    deploy_services
    post_deployment_tasks
    generate_deployment_report
    
    log_success "Deployment to $ENVIRONMENT completed successfully!"
}

# Main execution
main() {
    # Parse command line arguments
    parse_arguments "$@"
    
    # Set up logging
    mkdir -p "$LOG_DIR"
    exec 1> >(tee -a "$LOG_DIR/deploy.log")
    exec 2> >(tee -a "$LOG_DIR/deploy.log" >&2)
    
    log_info "Deployment script started"
    log_info "Log file: $LOG_DIR/deploy.log"
    
    # Run main deployment
    if main_deployment; then
        log_success "Deployment completed successfully"
        exit 0
    else
        log_error "Deployment failed"
        exit 1
    fi
}

# Run main function
main "$@"
