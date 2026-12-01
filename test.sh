docker compose down
docker image rm gopherpedia-gopher:latest
docker system prune -f
docker container list -a
docker image list
docker compose up -d
