up:
	docker compose up -d && sleep 5 && docker compose ps
psql:
	PGPASSWORD=lab psql -h localhost -p 5433 -U postgres -d lab
bench-init:
	docker exec pg-lab pgbench -i -s 50 -U postgres lab
bench:
	docker exec pg-lab pgbench -c 10 -T 300 -U postgres lab
logs:
	docker compose logs -f pg
down:
	docker compose down
clean:
	docker compose down -v
