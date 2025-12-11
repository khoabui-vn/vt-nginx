FROM nginx:alpine

# Copy all nginx configuration files
COPY . /etc/nginx/

# Create log directory
RUN mkdir -p /var/log/nginx

# Set proper permissions for SSL certificates
RUN chmod 600 /etc/nginx/ssl/*.key && \
    chmod 644 /etc/nginx/ssl/*.pem

# Test nginx configuration
RUN nginx -t

# Expose ports
EXPOSE 80 443

# Start nginx
CMD ["nginx", "-g", "daemon off;"]