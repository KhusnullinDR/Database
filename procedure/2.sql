SET search_path TO citylinkory, public;

CREATE OR REPLACE PROCEDURE release_expired_reserves(
    OUT p_closed_reserves integer,
    OUT p_released_quantity bigint,
    IN p_control_at timestamptz DEFAULT NULL
)
LANGUAGE plpgsql
SET search_path = citylinkory, public
AS $$
DECLARE
    v_control_at timestamptz;
    v_candidate record;
    v_remaining_quantity bigint;
BEGIN
    p_closed_reserves := 0;
    p_released_quantity := 0;
    v_control_at := COALESCE(p_control_at, clock_timestamp());

    FOR v_candidate IN
        SELECT r.reserve_id
          FROM reserves r
         WHERE r.status = 'активен'::reserve_status
           AND r.expires_at <= v_control_at
         ORDER BY r.reserve_id
         FOR UPDATE OF r SKIP LOCKED
    LOOP
        SELECT rb.remaining_quantity
          INTO v_remaining_quantity
          FROM reserve_balances rb
         WHERE rb.reserve_id = v_candidate.reserve_id;

        IF v_remaining_quantity IS NULL THEN
            CONTINUE;
        END IF;

        IF v_remaining_quantity < 0 THEN
            RAISE EXCEPTION 'По резерву % выдано больше, чем зарезервировано',
                v_candidate.reserve_id;
        END IF;

        IF v_remaining_quantity > 0 THEN
            UPDATE reserves
               SET status = 'истёк'::reserve_status
             WHERE reserve_id = v_candidate.reserve_id
               AND status = 'активен'::reserve_status;

            IF FOUND THEN
                p_closed_reserves := p_closed_reserves + 1;
                p_released_quantity := p_released_quantity + v_remaining_quantity;
            END IF;
        END IF;
    END LOOP;
END;
$$;
