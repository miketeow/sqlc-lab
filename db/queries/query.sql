-- name: GetMatrix :one
SELECT * FROM matrix WHERE id = $1;
