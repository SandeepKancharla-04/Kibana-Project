#!/bin/bash

# Enterprise Kibana Setup Script
# This script sets up the complete Elastic Stack with proper security and configuration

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
CERTS_DIR="$PROJECT_ROOT/certs"
CONFIG_DIR="$PROJECT_ROOT/config"

# Check if running as root
check_root() {
    if [[ $EUID -eq 0 ]]; then
        log_error "This script should not be run as root"
        exit 1
    fi
}

# Check prerequisites
check_prerequisites() {
    log_info "Checking prerequisites..."
    
    # Check Docker
    if ! command -v docker &> /dev/null; then
        log_error "Docker is not installed. Please install Docker first."
        exit 1
    fi
    
    # Check Docker Compose
    if ! command -v docker-compose &> /dev/null; then
        log_error "Docker Compose is not installed. Please install Docker Compose first."
        exit 1
    fi
    
    # Check Docker daemon
    if ! docker info &> /dev/null; then
        log_error "Docker daemon is not running. Please start Docker first."
        exit 1
    fi
    
    log_success "Prerequisites check passed"
}

# Setup environment file
setup_environment() {
    log_info "Setting up environment configuration..."
    
    if [[ ! -f "$ENV_FILE" ]]; then
        if [[ -f "${ENV_FILE}.example" ]]; then
            cp "${ENV_FILE}.example" "$ENV_FILE"
            log_warning "Environment file created from template. Please review and modify .env file."
        else
            log_error "Environment template file not found. Please create .env file manually."
            exit 1
        fi
    else
        log_info "Environment file already exists"
    fi
    
    # Source environment variables
    if [[ -f "$ENV_FILE" ]]; then
        set -a
        source "$ENV_FILE"
        set +a
    fi
}

# Generate SSL certificates
generate_certificates() {
    log_info "Generating SSL certificates..."
    
    if [[ ! -d "$CERTS_DIR" ]]; then
        mkdir -p "$CERTS_DIR"
    fi
    
    # Check if certificates already exist
    if [[ -f "$CERTS_DIR/ca.crt" && -f "$CERTS_DIR/elasticsearch.crt" && -f "$CERTS_DIR/kibana.crt" ]]; then
        log_info "SSL certificates already exist, skipping generation"
        return 0
    fi
    
    # Generate CA certificate
    log_info "Generating CA certificate..."
    openssl req -x509 -newkey rsa:4096 -keyout "$CERTS_DIR/ca.key" -out "$CERTS_DIR/ca.crt" -days 3650 -nodes \
        -subj "/C=US/ST=State/L=City/O=Organization/OU=IT/CN=Enterprise-Kibana-CA"
    
    # Generate Elasticsearch certificate
    log_info "Generating Elasticsearch certificate..."
    openssl req -newkey rsa:4096 -keyout "$CERTS_DIR/elasticsearch.key" -out "$CERTS_DIR/elasticsearch.csr -nodes \
        -subj "/C=US/ST=State/L=City/O=Organization/OU=IT/CN=elasticsearch"
    openssl x509 -req -in "$CERTS_DIR/elasticsearch.csr" -CA "$CERTS_DIR/ca.crt" -CAkey "$CERTS_DIR/ca.key" \
        -CAcreateserial -out "$CERTS_DIR/elasticsearch.crt" -days 3650
    
    # Generate Kibana certificate
    log_info "Generating Kibana certificate..."
    openssl req -newkey rsa:4096 -keyout "$CERTS_DIR/kibana.key" -out "$CERTS_DIR/kibana.csr" -nodes \
        -subj "/C=US/ST=State/L=City/O=Organization/OU=IT/CN=kibana"
    openssl x509 -req -in "$CERTS_DIR/kibana.csr" -CA "$CERTS_DIR/ca.crt" -CAkey "$CERTS_DIR/ca.key" \
        -CAcreateserial -out "$CERTS_DIR/kibana.crt" -days 3650
    
    # Set proper permissions
    chmod 600 "$CERTS_DIR"/*.key
    chmod 644 "$CERTS_DIR"/*.crt
    
    # Clean up CSR files
    rm -f "$CERTS_DIR"/*.csr
    
    log_success "SSL certificates generated successfully"
}

# Create configuration directories
create_config_dirs() {
    log_info "Creating configuration directories..."
    
    local dirs=(
        "$CONFIG_DIR/elasticsearch"
        "$CONFIG_DIR/kibana"
        "$CONFIG_DIR/logstash"
        "$CONFIG_DIR/logstash/pipelines"
        "$PROJECT_ROOT/dashboards"
        "$PROJECT_ROOT/scripts"
        "$PROJECT_ROOT/logs"
        "$PROJECT_ROOT/backups"
    )
    
    for dir in "${dirs[@]}"; do
        if [[ ! -d "$dir" ]]; then
            mkdir -p "$dir"
            log_info "Created directory: $dir"
        fi
    done
}

# Generate configuration files
generate_configs() {
    log_info "Generating configuration files..."
    
    # Elasticsearch configuration
    if [[ ! -f "$CONFIG_DIR/elasticsearch/elasticsearch.yml" ]]; then
        cat > "$CONFIG_DIR/elasticsearch/elasticsearch.yml" << 'EOF'
# Elasticsearch Configuration
cluster.name: ${ELASTIC_CLUSTER_NAME}
node.name: ${ELASTIC_NODE_NAME}
network.host: 0.0.0.0
http.port: 9200
discovery.type: single-node

# Security settings
xpack.security.enabled: true
xpack.security.http.ssl.enabled: true
xpack.security.transport.ssl.enabled: true

# Performance settings
bootstrap.memory_lock: true
indices.memory.index_buffer_size: 30%
indices.queries.cache.size: 20%

# Index settings
action.auto_create_index: false
action.destructive_requires_name: true

# Monitoring
xpack.monitoring.collection.enabled: true
EOF
        log_info "Generated Elasticsearch configuration"
    fi
    
    # Kibana configuration
    if [[ ! -f "$CONFIG_DIR/kibana/kibana.yml" ]]; then
        cat > "$CONFIG_DIR/kibana/kibana.yml" << 'EOF'
# Kibana Configuration
server.name: ${KIBANA_SERVER_NAME}
server.host: ${KIBANA_SERVER_HOST}
server.port: 5601
server.ssl.enabled: ${ENABLE_SSL}
server.ssl.key: /usr/share/kibana/config/certs/kibana.key
server.ssl.certificate: /usr/share/kibana/config/certs/kibana.crt
server.ssl.certificateAuthorities: /usr/share/kibana/config/certs/ca.crt

# Elasticsearch connection
elasticsearch.hosts: ["https://elasticsearch:9200"]
elasticsearch.username: elastic
elasticsearch.password: ${ELASTIC_PASSWORD}
elasticsearch.ssl.verificationMode: none

# Security
xpack.security.enabled: true
xpack.encryptedSavedObjects.encryptionKey: "your-encryption-key-here"

# Monitoring
xpack.monitoring.ui.container.elasticsearch.enabled: true
xpack.monitoring.ui.container.logstash.enabled: true

# Reporting
xpack.reporting.enabled: true
xpack.reporting.kibanaServer.hostname: kibana
xpack.reporting.kibanaServer.port: 5601
xpack.reporting.kibanaServer.protocol: https
EOF
        log_info "Generated Kibana configuration"
    fi
    
    # Logstash configuration
    if [[ ! -f "$CONFIG_DIR/logstash/logstash.yml" ]]; then
        cat > "$CONFIG_DIR/logstash/logstash.yml" << 'EOF'
# Logstash Configuration
http.host: "0.0.0.0"
xpack.monitoring.elasticsearch.hosts: ["https://elasticsearch:9200"]
xpack.monitoring.elasticsearch.username: elastic
xpack.monitoring.elasticsearch.password: ${ELASTIC_PASSWORD}
xpack.monitoring.elasticsearch.ssl.verification_mode: none
EOF
        log_info "Generated Logstash configuration"
    fi
    
    # Logstash pipelines configuration
    if [[ ! -f "$CONFIG_DIR/logstash/pipelines.yml" ]]; then
        cat > "$CONFIG_DIR/logstash/pipelines.yml" << 'EOF'
# Logstash Pipelines Configuration
- pipeline.id: main
  path.config: "/usr/share/logstash/pipeline"
  pipeline.workers: 2
  pipeline.batch.size: 125
  pipeline.batch.delay: 50
EOF
        log_info "Generated Logstash pipelines configuration"
    fi
}

# Start services
start_services() {
    log_info "Starting Elastic Stack services..."
    
    cd "$PROJECT_ROOT"
    
    # Pull latest images
    log_info "Pulling Docker images..."
    docker-compose pull
    
    # Start services
    log_info "Starting services..."
    docker-compose up -d
    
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
        if curl -s -k -u "elastic:${ELASTIC_PASSWORD:-changeme}" "https://localhost:9200/_cluster/health" &> /dev/null; then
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
    log_error "Check logs with: docker-compose logs"
    return 1
}

# Setup initial users and roles
setup_security() {
    log_info "Setting up security configuration..."
    
    # Wait for Elasticsearch to be ready
    sleep 10
    
    # Create additional users if needed
    if [[ -n "${KIBANA_USER:-}" && -n "${KIBANA_PASSWORD:-}" ]]; then
        log_info "Creating Kibana user..."
        curl -X POST -k -u "elastic:${ELASTIC_PASSWORD:-changeme}" \
            "https://localhost:9200/_security/user/$KIBANA_USER" \
            -H "Content-Type: application/json" \
            -d "{\"password\":\"$KIBANA_PASSWORD\",\"roles\":[\"kibana_system\"],\"full_name\":\"Kibana System User\"}"
    fi
    
    log_success "Security setup completed"
}

# Display final information
display_info() {
    log_success "Enterprise Kibana setup completed successfully!"
    echo
    echo "Access Information:"
    echo "=================="
    echo "Kibana URL: https://localhost:5601"
    echo "Elasticsearch URL: https://localhost:9200"
    echo "Logstash URL: http://localhost:9600"
    echo
    echo "Default Credentials:"
    echo "==================="
    echo "Username: elastic"
    echo "Password: ${ELASTIC_PASSWORD:-changeme}"
    echo
    echo "Next Steps:"
    echo "==========="
    echo "1. Access Kibana at https://localhost:5601"
    echo "2. Import dashboards: ./scripts/import-dashboards.sh"
    echo "3. Load sample data: ./scripts/load-sample-data.sh"
    echo "4. Configure monitoring: ./scripts/configure-monitoring.sh"
    echo
    echo "Useful Commands:"
    echo "================"
    echo "View logs: docker-compose logs -f"
    echo "Stop services: docker-compose down"
    echo "Restart services: docker-compose restart"
    echo "Check status: docker-compose ps"
}

# Main execution
main() {
    log_info "Starting Enterprise Kibana setup..."
    
    check_root
    check_prerequisites
    setup_environment
    generate_certificates
    create_config_dirs
    generate_configs
    start_services
    setup_security
    display_info
    
    log_success "Setup completed successfully!"
}

# Run main function
main "$@"
