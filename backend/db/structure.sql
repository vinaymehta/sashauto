SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: ai; Type: SCHEMA; Schema: -; Owner: -
--

CREATE SCHEMA ai;


--
-- Name: protect_finished_upload_batches(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_finished_upload_batches() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF OLD.status IN ('completed', 'failed') THEN
    RAISE EXCEPTION '% of % upload batch % is not allowed', TG_OP, OLD.status, OLD.id;
  END IF;
  IF TG_OP = 'DELETE' THEN
    RETURN OLD;
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: protect_snapshot_rows(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.protect_snapshot_rows() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF TG_OP = 'DELETE' THEN
    RAISE EXCEPTION 'DELETE on order_snapshot_rows is not allowed: historical records are immutable';
  END IF;
  IF OLD.details_loaded OR NEW.id IS DISTINCT FROM OLD.id OR NEW.upload_batch_id IS DISTINCT FROM OLD.upload_batch_id OR NEW.business_key_hash IS DISTINCT FROM OLD.business_key_hash OR NEW.ship_to_location IS DISTINCT FROM OLD.ship_to_location OR NEW.order_type IS DISTINCT FROM OLD.order_type OR NEW.po_number IS DISTINCT FROM OLD.po_number OR NEW.po_line_number IS DISTINCT FROM OLD.po_line_number OR NEW.part_number IS DISTINCT FROM OLD.part_number OR NEW.ship_date IS DISTINCT FROM OLD.ship_date OR NEW.commodity_type IS DISTINCT FROM OLD.commodity_type OR NEW.qty IS DISTINCT FROM OLD.qty OR NEW.previous_qty IS DISTINCT FROM OLD.previous_qty OR NEW.effective_qty IS DISTINCT FROM OLD.effective_qty OR NEW.quantity_source IS DISTINCT FROM OLD.quantity_source OR NEW.current_release_number IS DISTINCT FROM OLD.current_release_number OR NEW.current_release_date IS DISTINCT FROM OLD.current_release_date OR NEW.source_row_numbers IS DISTINCT FROM OLD.source_row_numbers OR NEW.created_at IS DISTINCT FROM OLD.created_at OR (OLD.due_date IS NOT NULL AND NEW.due_date IS DISTINCT FROM OLD.due_date) OR (OLD.unit IS NOT NULL AND NEW.unit IS DISTINCT FROM OLD.unit) OR (OLD.plant_code IS NOT NULL AND NEW.plant_code IS DISTINCT FROM OLD.plant_code) OR (OLD.last_asn_qty IS NOT NULL AND NEW.last_asn_qty IS DISTINCT FROM OLD.last_asn_qty) OR (OLD.last_asn_date IS NOT NULL AND NEW.last_asn_date IS DISTINCT FROM OLD.last_asn_date) OR (OLD.last_receipt_qty IS NOT NULL AND NEW.last_receipt_qty IS DISTINCT FROM OLD.last_receipt_qty) OR (OLD.last_receipt_date IS NOT NULL AND NEW.last_receipt_date IS DISTINCT FROM OLD.last_receipt_date) OR (OLD.last_packing_list_number IS NOT NULL AND NEW.last_packing_list_number IS DISTINCT FROM OLD.last_packing_list_number) OR (OLD.crossdock_location IS NOT NULL AND NEW.crossdock_location IS DISTINCT FROM OLD.crossdock_location) OR (OLD.dock_number IS NOT NULL AND NEW.dock_number IS DISTINCT FROM OLD.dock_number) OR (OLD.supplier_part_number IS NOT NULL AND NEW.supplier_part_number IS DISTINCT FROM OLD.supplier_part_number) OR (OLD.last_released_date IS NOT NULL AND NEW.last_released_date IS DISTINCT FROM OLD.last_released_date) OR (OLD.last_updated_date IS NOT NULL AND NEW.last_updated_date IS DISTINCT FROM OLD.last_updated_date) THEN
    RAISE EXCEPTION 'UPDATE on order_snapshot_rows is not allowed: historical records are immutable';
  END IF;
  RETURN NEW;
END;
$$;


--
-- Name: reject_history_mutation(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reject_history_mutation() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  RAISE EXCEPTION '% on % is not allowed: historical records are immutable', TG_OP, TG_TABLE_NAME;
END;
$$;


--
-- Name: reject_placement_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reject_placement_change() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF TG_OP = 'DELETE' AND current_setting('app.allow_po_delete', true) = 'on' THEN
    RETURN OLD;
  END IF;
  IF TG_OP = 'UPDATE' AND OLD.vendor_po_import_id IS NOT NULL AND NEW.id = OLD.id AND NEW.order_key = OLD.order_key
     AND NEW.order_row_id IS NOT DISTINCT FROM OLD.order_row_id AND NEW.created_at = OLD.created_at THEN
    RETURN NEW;
  END IF;
  RAISE EXCEPTION '% on % is not allowed: historical records are immutable', TG_OP, TG_TABLE_NAME;
END;
$$;


--
-- Name: reject_vendor_order_change(); Type: FUNCTION; Schema: public; Owner: -
--

CREATE FUNCTION public.reject_vendor_order_change() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
  IF TG_OP = 'DELETE' AND current_setting('app.allow_po_delete', true) = 'on' THEN
    RETURN OLD;
  END IF;
  IF TG_OP = 'DELETE' OR NEW.id IS DISTINCT FROM OLD.id
     OR NEW.vendor_order_placement_id IS DISTINCT FROM OLD.vendor_order_placement_id
     OR NEW.vendor_id IS DISTINCT FROM OLD.vendor_id
     OR (OLD.source <> 'file' AND (NEW.number IS DISTINCT FROM OLD.number OR NEW.qty IS DISTINCT FROM OLD.qty))
     OR NEW.unit_price IS DISTINCT FROM OLD.unit_price
     OR NEW.price_currency IS DISTINCT FROM OLD.price_currency OR NEW.price_note IS DISTINCT FROM OLD.price_note
     OR NEW.created_at IS DISTINCT FROM OLD.created_at THEN
    RAISE EXCEPTION 'placed vendor orders are locked: % of the allocation is not allowed', TG_OP;
  END IF;
  RETURN NEW;
END;
$$;


SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: address_changes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.address_changes (
    id bigint NOT NULL,
    upload_batch_id bigint,
    previous_upload_batch_id bigint,
    order_row_id bigint,
    previous_order_row_id bigint,
    group_key character varying(64) NOT NULL,
    po_number character varying NOT NULL,
    part_number character varying NOT NULL,
    order_type character varying NOT NULL,
    ship_date date NOT NULL,
    old_address text,
    new_address text,
    created_at timestamp(6) without time zone NOT NULL,
    manual_order_id bigint,
    CONSTRAINT address_changes_source_present CHECK (((manual_order_id IS NOT NULL) OR ((upload_batch_id IS NOT NULL) AND (previous_upload_batch_id IS NOT NULL) AND (order_row_id IS NOT NULL) AND (previous_order_row_id IS NOT NULL))))
);


--
-- Name: upload_batches; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.upload_batches (
    id bigint NOT NULL,
    version_number integer,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    uploaded_by_id bigint NOT NULL,
    previous_upload_batch_id bigint,
    original_filename character varying NOT NULL,
    file_sha256 character varying(64) NOT NULL,
    byte_size bigint NOT NULL,
    content_type character varying,
    source_row_count integer,
    row_count integer,
    duplicate_rows_merged integer,
    unknown_quantity_count integer,
    compared_count integer,
    increase_count integer,
    decrease_count integer,
    unchanged_count integer,
    new_row_count integer,
    missing_row_count integer,
    error_code character varying,
    error_message text,
    validation_errors jsonb DEFAULT '[]'::jsonb NOT NULL,
    warnings jsonb DEFAULT '[]'::jsonb NOT NULL,
    processing_started_at timestamp(6) without time zone,
    completed_at timestamp(6) without time zone,
    failed_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    address_change_count integer,
    moq_alert_count integer,
    rescheduled_count integer,
    business character varying DEFAULT 'dtp'::character varying NOT NULL,
    CONSTRAINT upload_batches_business_valid CHECK (((business)::text = ANY (ARRAY[('dtp'::character varying)::text, ('gmbh'::character varying)::text]))),
    CONSTRAINT upload_batches_status_valid CHECK (((status)::text = ANY (ARRAY[('pending'::character varying)::text, ('processing'::character varying)::text, ('completed'::character varying)::text, ('failed'::character varying)::text]))),
    CONSTRAINT upload_batches_version_iff_completed CHECK ((((status)::text = 'completed'::text) = (version_number IS NOT NULL)))
);


--
-- Name: address_changes; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.address_changes AS
 SELECT b.business,
    c.upload_batch_id AS upload_id,
    b.completed_at AS detected_at,
    c.po_number,
    c.part_number,
    c.order_type,
    c.ship_date,
    c.old_address,
    c.new_address
   FROM (public.address_changes c
     JOIN public.upload_batches b ON ((b.id = c.upload_batch_id)));


--
-- Name: invoice_allocations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.invoice_allocations (
    id bigint NOT NULL,
    invoice_id bigint NOT NULL,
    line_index integer NOT NULL,
    order_key character varying(64) NOT NULL,
    order_row_id bigint,
    manual_order_id bigint,
    po_number character varying NOT NULL,
    po_line_number character varying NOT NULL,
    part_number character varying NOT NULL,
    order_type character varying NOT NULL,
    ship_date date NOT NULL,
    order_qty numeric(15,3),
    qty numeric(15,3) NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT invoice_allocations_one_order CHECK (((order_row_id IS NULL) <> (manual_order_id IS NULL))),
    CONSTRAINT invoice_allocations_qty_positive CHECK ((qty > (0)::numeric))
);


--
-- Name: invoices; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.invoices (
    id bigint NOT NULL,
    kind character varying NOT NULL,
    business character varying,
    invoice_number character varying(64) NOT NULL,
    invoice_date date NOT NULL,
    exporter character varying,
    original_filename character varying NOT NULL,
    lines jsonb DEFAULT '[]'::jsonb NOT NULL,
    unmatched_lines jsonb DEFAULT '[]'::jsonb NOT NULL,
    total_qty numeric(15,3) DEFAULT 0.0 NOT NULL,
    matched_qty numeric(15,3) DEFAULT 0.0 NOT NULL,
    uploaded_by_id bigint NOT NULL,
    removed_at timestamp(6) without time zone,
    removed_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT invoices_kind_valid CHECK (((kind)::text = ANY (ARRAY[('india'::character varying)::text, ('inc'::character varying)::text])))
);


--
-- Name: invoice_lines; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.invoice_lines AS
 SELECT i.kind,
    i.business,
    i.invoice_number,
    i.invoice_date,
    a.po_number,
    a.po_line_number,
    a.part_number,
    a.order_type,
    a.ship_date,
    a.order_qty,
    a.qty
   FROM (public.invoice_allocations a
     JOIN public.invoices i ON ((i.id = a.invoice_id)))
  WHERE (i.removed_at IS NULL);


--
-- Name: invoices; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.invoices AS
 SELECT kind,
    business,
    invoice_number,
    invoice_date,
    exporter,
    total_qty,
    matched_qty,
    jsonb_array_length(COALESCE(unmatched_lines, '[]'::jsonb)) AS unmatched_line_count,
    created_at AS uploaded_at
   FROM public.invoices i
  WHERE (removed_at IS NULL);


--
-- Name: moq_alerts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.moq_alerts (
    id bigint NOT NULL,
    upload_batch_id bigint,
    order_row_id bigint,
    product_id bigint NOT NULL,
    group_key character varying(64) NOT NULL,
    po_number character varying NOT NULL,
    part_number character varying NOT NULL,
    order_type character varying NOT NULL,
    ship_date date NOT NULL,
    qty numeric(15,3) NOT NULL,
    moq numeric(15,3) NOT NULL,
    new_alert boolean NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    manual_order_id bigint,
    firm_qty numeric(15,3),
    po_issued_qty numeric(15,3),
    received_qty numeric(15,3),
    description character varying,
    sash_part character varying,
    CONSTRAINT moq_alerts_one_order CHECK (((order_row_id IS NULL) <> (manual_order_id IS NULL))),
    CONSTRAINT moq_alerts_source_present CHECK (((upload_batch_id IS NOT NULL) OR (manual_order_id IS NOT NULL)))
);


--
-- Name: moq_alerts; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.moq_alerts AS
 SELECT b.business,
    a.upload_batch_id AS upload_id,
    b.completed_at AS detected_at,
    a.po_number,
    a.part_number,
    a.order_type,
    a.ship_date,
    a.qty,
    a.moq,
    a.firm_qty,
    a.po_issued_qty,
    a.received_qty,
    a.new_alert,
    a.sash_part,
    a.description
   FROM (public.moq_alerts a
     JOIN public.upload_batches b ON ((b.id = a.upload_batch_id)));


--
-- Name: order_uploads; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.order_uploads AS
 SELECT id AS upload_id,
    business,
    version_number,
    status,
    original_filename,
    created_at AS uploaded_at,
    completed_at,
    row_count,
    new_row_count,
    missing_row_count,
    increase_count,
    decrease_count,
    unchanged_count,
    rescheduled_count,
    address_change_count,
    moq_alert_count,
    (id = ( SELECT l.id
           FROM public.upload_batches l
          WHERE (((l.business)::text = (b.business)::text) AND ((l.status)::text = 'completed'::text))
          ORDER BY l.version_number DESC
         LIMIT 1)) AS is_latest
   FROM public.upload_batches b;


--
-- Name: manual_orders; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.manual_orders (
    id bigint NOT NULL,
    group_key character varying(64) NOT NULL,
    po_number character varying NOT NULL,
    part_number character varying NOT NULL,
    order_type character varying NOT NULL,
    ship_date date NOT NULL,
    po_line_number character varying NOT NULL,
    ship_to_location character varying NOT NULL,
    commodity_type character varying,
    qty numeric(15,3),
    previous_qty numeric(15,3),
    effective_qty numeric(15,3),
    quantity_source character varying NOT NULL,
    due_date date,
    unit character varying,
    plant_code character varying,
    last_asn_qty numeric(15,3),
    last_asn_date date,
    last_receipt_qty numeric(15,3),
    last_receipt_date date,
    last_packing_list_number character varying,
    crossdock_location character varying,
    dock_number character varying,
    supplier_part_number character varying,
    last_released_date date,
    last_updated_date date,
    source_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    source_columns character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    created_by_id bigint NOT NULL,
    updated_by_id bigint NOT NULL,
    deleted_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    business character varying DEFAULT 'dtp'::character varying NOT NULL,
    CONSTRAINT manual_orders_business_valid CHECK (((business)::text = ANY (ARRAY[('dtp'::character varying)::text, ('gmbh'::character varying)::text]))),
    CONSTRAINT manual_orders_quantities_non_negative CHECK (((qty >= (0)::numeric) AND (previous_qty >= (0)::numeric) AND (last_asn_qty >= (0)::numeric) AND (last_receipt_qty >= (0)::numeric))),
    CONSTRAINT manual_orders_quantity_source_valid CHECK (((quantity_source)::text = ANY (ARRAY[('qty'::character varying)::text, ('previous_qty'::character varying)::text, ('unknown'::character varying)::text])))
);


--
-- Name: order_deliveries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.order_deliveries (
    id bigint NOT NULL,
    order_key character varying(64) NOT NULL,
    kind character varying NOT NULL,
    order_row_id bigint,
    manual_order_id bigint,
    po_number character varying NOT NULL,
    po_line_number character varying NOT NULL,
    part_number character varying NOT NULL,
    order_type character varying NOT NULL,
    ship_date date NOT NULL,
    delivered_on date NOT NULL,
    note character varying(500),
    marked_by_id bigint NOT NULL,
    removed_at timestamp(6) without time zone,
    removed_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    invoice_number character varying(64),
    invoice_lines jsonb DEFAULT '[]'::jsonb NOT NULL,
    CONSTRAINT order_deliveries_dispatch_invoice CHECK ((((kind)::text <> 'dispatched'::text) OR (invoice_number IS NOT NULL))),
    CONSTRAINT order_deliveries_kind_valid CHECK (((kind)::text = ANY (ARRAY[('received'::character varying)::text, ('dispatched'::character varying)::text, ('inbound'::character varying)::text, ('outbound'::character varying)::text]))),
    CONSTRAINT order_deliveries_one_order CHECK (((order_row_id IS NULL) <> (manual_order_id IS NULL)))
);


--
-- Name: order_firm_dates; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.order_firm_dates (
    id bigint NOT NULL,
    order_key character varying(64) NOT NULL,
    firm_on date NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: order_rows; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.order_rows (
    id bigint NOT NULL,
    upload_batch_id bigint NOT NULL,
    source_row_number integer NOT NULL,
    group_key character varying(64) NOT NULL,
    current boolean NOT NULL,
    group_row_count integer NOT NULL,
    po_number character varying NOT NULL,
    part_number character varying NOT NULL,
    order_type character varying NOT NULL,
    ship_date date NOT NULL,
    po_line_number character varying NOT NULL,
    ship_to_location character varying NOT NULL,
    commodity_type character varying,
    qty numeric(15,3),
    previous_qty numeric(15,3),
    effective_qty numeric(15,3),
    quantity_source character varying NOT NULL,
    due_date date,
    unit character varying,
    plant_code character varying,
    last_asn_qty numeric(15,3),
    last_asn_date date,
    last_receipt_qty numeric(15,3),
    last_receipt_date date,
    last_packing_list_number character varying,
    crossdock_location character varying,
    dock_number character varying,
    supplier_part_number character varying,
    last_released_date date,
    last_updated_date date,
    source_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    source_columns character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT order_rows_quantity_source_valid CHECK (((quantity_source)::text = ANY (ARRAY[('qty'::character varying)::text, ('previous_qty'::character varying)::text, ('unknown'::character varying)::text])))
);


--
-- Name: orders; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.orders AS
 SELECT b.business,
    'upload'::text AS source,
    r.upload_batch_id AS upload_id,
    r.po_number,
    r.po_line_number,
    r.part_number,
    r.order_type,
    r.ship_date,
    r.due_date,
    r.qty,
    r.previous_qty,
    r.effective_qty,
    r.ship_to_location,
    r.commodity_type,
    r.unit,
    r.plant_code,
    r.last_asn_qty,
    r.last_asn_date,
    r.last_receipt_qty,
    r.last_receipt_date,
    r.supplier_part_number,
    f.firm_on AS firm_date,
    ( SELECT d.kind
           FROM public.order_deliveries d
          WHERE ((d.removed_at IS NULL) AND ((d.order_key)::text = encode(sha256(convert_to(concat_ws(chr(31), encode(sha256(convert_to(concat_ws(chr(31), r.po_number, r.part_number, r.order_type), 'UTF8'::name)), 'hex'::text), r.po_line_number, to_char((r.ship_date)::timestamp with time zone, 'YYYY-MM-DD'::text)), 'UTF8'::name)), 'hex'::text)))
          ORDER BY (array_position(ARRAY['received'::character varying, 'dispatched'::character varying, 'inbound'::character varying, 'outbound'::character varying], d.kind)) DESC
         LIMIT 1) AS status_mark
   FROM ((public.order_rows r
     JOIN public.upload_batches b ON ((b.id = r.upload_batch_id)))
     LEFT JOIN public.order_firm_dates f ON (((f.order_key)::text = encode(sha256(convert_to(concat_ws(chr(31), encode(sha256(convert_to(concat_ws(chr(31), r.po_number, r.part_number, r.order_type), 'UTF8'::name)), 'hex'::text), r.po_line_number, to_char((r.ship_date)::timestamp with time zone, 'YYYY-MM-DD'::text)), 'UTF8'::name)), 'hex'::text))))
  WHERE (b.id IN ( SELECT DISTINCT ON (upload_batches.business) upload_batches.id
           FROM public.upload_batches
          WHERE ((upload_batches.status)::text = 'completed'::text)
          ORDER BY upload_batches.business, upload_batches.version_number DESC))
UNION ALL
 SELECT m.business,
    'manual'::text AS source,
    NULL::bigint AS upload_id,
    m.po_number,
    m.po_line_number,
    m.part_number,
    m.order_type,
    m.ship_date,
    m.due_date,
    m.qty,
    m.previous_qty,
    m.effective_qty,
    m.ship_to_location,
    m.commodity_type,
    m.unit,
    m.plant_code,
    m.last_asn_qty,
    m.last_asn_date,
    m.last_receipt_qty,
    m.last_receipt_date,
    m.supplier_part_number,
    NULL::date AS firm_date,
    ( SELECT d.kind
           FROM public.order_deliveries d
          WHERE ((d.removed_at IS NULL) AND ((d.order_key)::text = encode(sha256(convert_to((('manual'::text || chr(31)) || (m.id)::text), 'UTF8'::name)), 'hex'::text)))
          ORDER BY (array_position(ARRAY['received'::character varying, 'dispatched'::character varying, 'inbound'::character varying, 'outbound'::character varying], d.kind)) DESC
         LIMIT 1) AS status_mark
   FROM public.manual_orders m
  WHERE (m.deleted_at IS NULL);


--
-- Name: price_changes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.price_changes (
    id bigint NOT NULL,
    product_id bigint NOT NULL,
    vendor_product_id bigint,
    kind character varying NOT NULL,
    vendor_name character varying,
    old_amount numeric(15,4),
    new_amount numeric(15,4),
    old_set_amount numeric(15,4),
    new_set_amount numeric(15,4),
    currency character varying(3),
    source character varying NOT NULL,
    upload_batch_id bigint,
    changed_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT price_changes_kind_valid CHECK (((kind)::text = ANY (ARRAY[('customer'::character varying)::text, ('vendor'::character varying)::text]))),
    CONSTRAINT price_changes_source_valid CHECK (((source)::text = ANY (ARRAY[('upload'::character varying)::text, ('manual'::character varying)::text, ('import'::character varying)::text])))
);


--
-- Name: products; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.products (
    id bigint NOT NULL,
    part_number character varying NOT NULL,
    commodity_type character varying,
    source character varying NOT NULL,
    created_by_id bigint,
    first_seen_upload_batch_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    moq numeric(15,3),
    sash_part character varying,
    vendor_part character varying,
    description text,
    weight_kg numeric(12,4),
    pack_size integer DEFAULT 1 NOT NULL,
    moq_sets numeric(15,3),
    moq_text character varying(200),
    customer_price numeric(15,4),
    discontinued boolean DEFAULT false NOT NULL,
    CONSTRAINT products_customer_price_valid CHECK (((customer_price IS NULL) OR (customer_price >= (0)::numeric))),
    CONSTRAINT products_moq_positive CHECK (((moq IS NULL) OR (moq > (0)::numeric))),
    CONSTRAINT products_moq_sets_positive CHECK (((moq_sets IS NULL) OR (moq_sets > (0)::numeric))),
    CONSTRAINT products_pack_size_positive CHECK ((pack_size >= 1)),
    CONSTRAINT products_source_valid CHECK (((source)::text = ANY (ARRAY[('upload'::character varying)::text, ('manual'::character varying)::text]))),
    CONSTRAINT products_weight_valid CHECK (((weight_kg IS NULL) OR (weight_kg >= (0)::numeric)))
);


--
-- Name: price_changes; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.price_changes AS
 SELECT p.part_number,
    c.kind,
    c.vendor_name,
    c.old_amount,
    c.new_amount,
    c.old_set_amount,
    c.new_set_amount,
    c.currency,
    c.source,
    c.created_at AS changed_at
   FROM (public.price_changes c
     JOIN public.products p ON ((p.id = c.product_id)));


--
-- Name: products; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.products AS
 SELECT part_number,
    sash_part,
    vendor_part,
    description,
    commodity_type,
    moq,
    moq_sets,
    moq_text,
    pack_size,
    customer_price,
    weight_kg,
    discontinued,
    created_at
   FROM public.products p;


--
-- Name: quantity_changes; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.quantity_changes (
    id bigint NOT NULL,
    upload_batch_id bigint,
    previous_upload_batch_id bigint,
    order_snapshot_row_id bigint,
    previous_order_snapshot_row_id bigint,
    business_key_hash character varying(64) NOT NULL,
    ship_to_location character varying NOT NULL,
    order_type character varying NOT NULL,
    po_number character varying NOT NULL,
    po_line_number character varying NOT NULL,
    part_number character varying NOT NULL,
    ship_date date NOT NULL,
    commodity_type character varying,
    old_qty numeric(15,3) NOT NULL,
    new_qty numeric(15,3) NOT NULL,
    difference numeric(15,3) NOT NULL,
    direction character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    order_row_id bigint,
    previous_order_row_id bigint,
    manual_order_id bigint,
    previous_ship_date date,
    CONSTRAINT quantity_changes_difference_valid CHECK (((difference = (new_qty - old_qty)) AND ((difference <> (0)::numeric) OR ((direction)::text = ANY (ARRAY[('added'::character varying)::text, ('removed'::character varying)::text, ('rescheduled'::character varying)::text]))))),
    CONSTRAINT quantity_changes_direction_valid CHECK (((((direction)::text = 'increase'::text) AND (difference > (0)::numeric)) OR (((direction)::text = 'decrease'::text) AND (difference < (0)::numeric)) OR (((direction)::text = 'added'::text) AND (old_qty = (0)::numeric)) OR (((direction)::text = 'removed'::text) AND (new_qty = (0)::numeric)) OR (((direction)::text = 'rescheduled'::text) AND (difference = (0)::numeric) AND (previous_ship_date IS NOT NULL)))),
    CONSTRAINT quantity_changes_source_present CHECK (((manual_order_id IS NOT NULL) OR ((upload_batch_id IS NOT NULL) AND (previous_upload_batch_id IS NOT NULL))))
);


--
-- Name: quantity_changes; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.quantity_changes AS
 SELECT b.business,
    c.upload_batch_id AS upload_id,
    b.completed_at AS detected_at,
    c.po_number,
    c.po_line_number,
    c.part_number,
    c.order_type,
    c.ship_date,
    c.previous_ship_date,
    c.old_qty,
    c.new_qty,
    c.difference,
    c.direction,
    c.ship_to_location
   FROM (public.quantity_changes c
     JOIN public.upload_batches b ON ((b.id = c.upload_batch_id)));


--
-- Name: status_marks; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.status_marks AS
 SELECT COALESCE(b.business, m.business) AS business,
    d.kind,
    d.po_number,
    d.po_line_number,
    d.part_number,
    d.order_type,
    d.ship_date,
    d.delivered_on,
    d.invoice_number,
    d.note,
    d.created_at AS marked_at
   FROM (((public.order_deliveries d
     LEFT JOIN public.order_rows r ON ((r.id = d.order_row_id)))
     LEFT JOIN public.upload_batches b ON ((b.id = r.upload_batch_id)))
     LEFT JOIN public.manual_orders m ON ((m.id = d.manual_order_id)))
  WHERE (d.removed_at IS NULL);


--
-- Name: vendor_order_placements; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vendor_order_placements (
    id bigint NOT NULL,
    order_key character varying(64) NOT NULL,
    order_row_id bigint,
    upload_batch_id bigint,
    product_id bigint,
    po_number character varying NOT NULL,
    po_line_number character varying NOT NULL,
    part_number character varying NOT NULL,
    order_type character varying NOT NULL,
    ship_date date NOT NULL,
    due_date date,
    unit character varying,
    order_qty numeric(15,3) NOT NULL,
    moq numeric(15,3),
    placed_by_id bigint NOT NULL,
    placed_at timestamp(6) without time zone NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    manual_order_id bigint,
    allocated_qty numeric(15,3),
    vendor_po_import_id bigint,
    show_part_number boolean DEFAULT true NOT NULL,
    CONSTRAINT vendor_order_placements_allocated_positive CHECK (((allocated_qty IS NULL) OR (allocated_qty > (0)::numeric))),
    CONSTRAINT vendor_order_placements_one_order CHECK ((((manual_order_id IS NOT NULL) AND (order_row_id IS NULL) AND (upload_batch_id IS NULL)) OR ((manual_order_id IS NULL) AND (order_row_id IS NOT NULL) AND (upload_batch_id IS NOT NULL)))),
    CONSTRAINT vendor_order_placements_qty_positive CHECK ((order_qty > (0)::numeric))
);


--
-- Name: vendor_order_receipts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vendor_order_receipts (
    id bigint NOT NULL,
    vendor_order_id bigint NOT NULL,
    received_on date NOT NULL,
    invoice_number character varying NOT NULL,
    qty numeric(15,3) NOT NULL,
    rate numeric(15,4),
    value numeric(15,2),
    vendor_po_import_id bigint,
    created_by_id bigint NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT vendor_order_receipts_qty_positive CHECK ((qty > (0)::numeric))
);


--
-- Name: vendor_orders; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vendor_orders (
    id bigint NOT NULL,
    vendor_order_placement_id bigint NOT NULL,
    vendor_id bigint NOT NULL,
    number character varying NOT NULL,
    qty numeric(15,3) NOT NULL,
    unit_price numeric(15,4),
    price_currency character varying(3),
    price_note character varying,
    email_status character varying DEFAULT 'not_sent'::character varying NOT NULL,
    email_recipient character varying,
    email_attempts integer DEFAULT 0 NOT NULL,
    email_last_error text,
    email_last_attempt_at timestamp(6) without time zone,
    email_sent_at timestamp(6) without time zone,
    email_provider_message_id character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    unit character varying DEFAULT 'sets'::character varying NOT NULL,
    ship_date date,
    order_placed_at timestamp(6) without time zone,
    order_placed_by_id bigint,
    source character varying DEFAULT 'app'::character varying NOT NULL,
    goods_received_at timestamp(6) without time zone,
    goods_received_by_id bigint,
    order_date date,
    source_order_key character varying(64),
    CONSTRAINT vendor_orders_email_status_valid CHECK (((email_status)::text = ANY (ARRAY[('not_sent'::character varying)::text, ('pending'::character varying)::text, ('sent'::character varying)::text, ('failed'::character varying)::text, ('no_email'::character varying)::text]))),
    CONSTRAINT vendor_orders_qty_positive CHECK ((qty > (0)::numeric)),
    CONSTRAINT vendor_orders_source_valid CHECK (((source)::text = ANY (ARRAY[('app'::character varying)::text, ('file'::character varying)::text]))),
    CONSTRAINT vendor_orders_unit_valid CHECK (((unit)::text = ANY (ARRAY[('sets'::character varying)::text, ('pcs'::character varying)::text])))
);


--
-- Name: vendors; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vendors (
    id bigint NOT NULL,
    name character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    email character varying,
    address text,
    gst character varying(32),
    phone character varying(200),
    code character varying(20),
    vendor_type character varying DEFAULT 'business'::character varying NOT NULL,
    salutation character varying(10),
    first_name character varying(100),
    last_name character varying(100),
    company_name character varying(200),
    mobile character varying(200),
    language character varying(40) DEFAULT 'English'::character varying NOT NULL,
    gst_treatment character varying,
    place_of_supply character varying(60),
    pan character varying(10),
    tax_preference character varying DEFAULT 'taxable'::character varying NOT NULL,
    currency character varying(3) DEFAULT 'INR'::character varying NOT NULL,
    payment_terms character varying(200),
    lead_days integer,
    gst_rate numeric(5,2),
    tax_officer_address text,
    portal_enabled boolean DEFAULT false NOT NULL,
    remarks text,
    commodity_tags character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    process_tags character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    commodity_auto character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    commodity_removed character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    CONSTRAINT vendors_gst_rate_valid CHECK (((gst_rate IS NULL) OR (gst_rate >= (0)::numeric))),
    CONSTRAINT vendors_lead_days_valid CHECK (((lead_days IS NULL) OR (lead_days >= 0))),
    CONSTRAINT vendors_tax_preference_valid CHECK (((tax_preference)::text = ANY (ARRAY[('taxable'::character varying)::text, ('tax_exempt'::character varying)::text]))),
    CONSTRAINT vendors_type_valid CHECK (((vendor_type)::text = ANY (ARRAY[('business'::character varying)::text, ('individual'::character varying)::text])))
);


--
-- Name: vendor_po_receipts; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.vendor_po_receipts AS
 SELECT o.number AS vendor_po,
    v.name AS vendor_name,
    p.po_number,
    p.part_number,
    x.received_on,
    x.invoice_number,
    x.qty,
    x.rate,
    x.value
   FROM (((public.vendor_order_receipts x
     JOIN public.vendor_orders o ON ((o.id = x.vendor_order_id)))
     JOIN public.vendors v ON ((v.id = o.vendor_id)))
     JOIN public.vendor_order_placements p ON ((p.id = o.vendor_order_placement_id)));


--
-- Name: vendor_pos; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.vendor_pos AS
 SELECT o.number AS vendor_po,
    v.name AS vendor_name,
    COALESCE(b.business, m.business) AS business,
    p.po_number,
    p.po_line_number,
    p.part_number,
    p.order_type,
    p.ship_date,
    o.qty,
    o.unit,
    o.unit_price,
    o.price_currency,
    o.order_date,
    o.order_placed_at,
    o.goods_received_at,
    o.source,
    COALESCE(( SELECT sum(x.qty) AS sum
           FROM public.vendor_order_receipts x
          WHERE (x.vendor_order_id = o.id)), (0)::numeric) AS received_qty,
    o.created_at
   FROM ((((public.vendor_orders o
     JOIN public.vendors v ON ((v.id = o.vendor_id)))
     JOIN public.vendor_order_placements p ON ((p.id = o.vendor_order_placement_id)))
     LEFT JOIN public.upload_batches b ON ((b.id = p.upload_batch_id)))
     LEFT JOIN public.manual_orders m ON ((m.id = p.manual_order_id)));


--
-- Name: vendor_products; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vendor_products (
    id bigint NOT NULL,
    vendor_id bigint NOT NULL,
    product_id bigint NOT NULL,
    sash_part character varying,
    vendor_part character varying,
    description text,
    moq numeric(15,3),
    weight_kg numeric(12,4),
    price_amount numeric(15,4),
    price_currency character varying(3) DEFAULT 'INR'::character varying NOT NULL,
    price_note character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    pack_size integer DEFAULT 1 NOT NULL,
    moq_sets numeric(15,3),
    set_price_amount numeric(15,4),
    moq_text character varying(200),
    price_text character varying(200),
    available_qty numeric(15,3),
    CONSTRAINT vendor_products_available_qty_non_negative CHECK (((available_qty IS NULL) OR (available_qty >= (0)::numeric))),
    CONSTRAINT vendor_products_currency_valid CHECK (((price_currency)::text = ANY (ARRAY[('INR'::character varying)::text, ('USD'::character varying)::text, ('EUR'::character varying)::text, ('CNY'::character varying)::text, ('GBP'::character varying)::text]))),
    CONSTRAINT vendor_products_moq_positive CHECK (((moq IS NULL) OR (moq > (0)::numeric))),
    CONSTRAINT vendor_products_moq_sets_positive CHECK (((moq_sets IS NULL) OR (moq_sets > (0)::numeric))),
    CONSTRAINT vendor_products_pack_size_positive CHECK ((pack_size >= 1)),
    CONSTRAINT vendor_products_price_valid CHECK (((price_amount IS NULL) OR (price_amount >= (0)::numeric))),
    CONSTRAINT vendor_products_set_price_valid CHECK (((set_price_amount IS NULL) OR (set_price_amount >= (0)::numeric))),
    CONSTRAINT vendor_products_weight_valid CHECK (((weight_kg IS NULL) OR (weight_kg >= (0)::numeric)))
);


--
-- Name: vendor_products; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.vendor_products AS
 SELECT v.name AS vendor_name,
    p.part_number,
    vp.sash_part,
    vp.vendor_part,
    vp.description,
    vp.moq,
    vp.moq_sets,
    vp.moq_text,
    vp.pack_size,
    vp.price_amount,
    vp.set_price_amount,
    vp.price_currency,
    vp.price_text,
    vp.available_qty,
    vp.weight_kg,
    vp.updated_at
   FROM ((public.vendor_products vp
     JOIN public.vendors v ON ((v.id = vp.vendor_id)))
     JOIN public.products p ON ((p.id = vp.product_id)));


--
-- Name: vendors; Type: VIEW; Schema: ai; Owner: -
--

CREATE VIEW ai.vendors AS
 SELECT name,
    code,
    vendor_type,
    company_name,
    currency,
    payment_terms,
    lead_days,
    place_of_supply,
    gst_rate,
    portal_enabled,
    created_at
   FROM public.vendors v;


--
-- Name: active_storage_attachments; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_attachments (
    id bigint NOT NULL,
    name character varying NOT NULL,
    record_type character varying NOT NULL,
    record_id bigint NOT NULL,
    blob_id bigint NOT NULL,
    created_at timestamp(6) without time zone NOT NULL
);


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_attachments_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_attachments_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_attachments_id_seq OWNED BY public.active_storage_attachments.id;


--
-- Name: active_storage_blobs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_blobs (
    id bigint NOT NULL,
    key character varying NOT NULL,
    filename character varying NOT NULL,
    content_type character varying,
    metadata text,
    service_name character varying NOT NULL,
    byte_size bigint NOT NULL,
    checksum character varying,
    created_at timestamp(6) without time zone NOT NULL
);


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_blobs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_blobs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_blobs_id_seq OWNED BY public.active_storage_blobs.id;


--
-- Name: active_storage_variant_records; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.active_storage_variant_records (
    id bigint NOT NULL,
    blob_id bigint NOT NULL,
    variation_digest character varying NOT NULL
);


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.active_storage_variant_records_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: active_storage_variant_records_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.active_storage_variant_records_id_seq OWNED BY public.active_storage_variant_records.id;


--
-- Name: address_changes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.address_changes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: address_changes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.address_changes_id_seq OWNED BY public.address_changes.id;


--
-- Name: ageing_digests; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ageing_digests (
    id bigint NOT NULL,
    mode character varying NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    as_of date NOT NULL,
    upload_batch_id bigint,
    requested_by_id bigint,
    recipients character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    subject character varying,
    counts jsonb DEFAULT '{}'::jsonb NOT NULL,
    row_count integer DEFAULT 0 NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    last_error text,
    provider_message_id character varying,
    last_attempt_at timestamp(6) without time zone,
    sent_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT ageing_digests_mode_valid CHECK (((mode)::text = ANY (ARRAY[('scheduled'::character varying)::text, ('manual'::character varying)::text, ('preview'::character varying)::text, ('baseline'::character varying)::text, ('upload'::character varying)::text]))),
    CONSTRAINT ageing_digests_status_valid CHECK (((status)::text = ANY (ARRAY[('pending'::character varying)::text, ('sent'::character varying)::text, ('failed'::character varying)::text, ('skipped'::character varying)::text])))
);


--
-- Name: ageing_digests_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ageing_digests_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ageing_digests_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ageing_digests_id_seq OWNED BY public.ageing_digests.id;


--
-- Name: ageing_notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ageing_notifications (
    id bigint NOT NULL,
    business_key_hash character varying(64) NOT NULL,
    threshold integer NOT NULL,
    ageing_digest_id bigint NOT NULL,
    order_snapshot_row_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    order_row_id bigint,
    CONSTRAINT ageing_notifications_threshold_valid CHECK ((threshold = ANY (ARRAY[30, 60, 90])))
);


--
-- Name: ageing_notifications_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ageing_notifications_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ageing_notifications_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ageing_notifications_id_seq OWNED BY public.ageing_notifications.id;


--
-- Name: ai_conversations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_conversations (
    id bigint NOT NULL,
    user_id bigint NOT NULL,
    title character varying NOT NULL,
    business character varying,
    transcript jsonb DEFAULT '[]'::jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: ai_conversations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ai_conversations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ai_conversations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ai_conversations_id_seq OWNED BY public.ai_conversations.id;


--
-- Name: ai_messages; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ai_messages (
    id bigint NOT NULL,
    ai_conversation_id bigint NOT NULL,
    role character varying NOT NULL,
    content text,
    status character varying DEFAULT 'done'::character varying NOT NULL,
    steps jsonb DEFAULT '[]'::jsonb NOT NULL,
    error text,
    usage jsonb DEFAULT '{}'::jsonb NOT NULL,
    provider character varying,
    model character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    suggestions jsonb DEFAULT '[]'::jsonb NOT NULL,
    feedback character varying,
    feedback_note text,
    CONSTRAINT ai_messages_feedback_valid CHECK (((feedback IS NULL) OR ((feedback)::text = ANY ((ARRAY['up'::character varying, 'down'::character varying])::text[])))),
    CONSTRAINT ai_messages_role_valid CHECK (((role)::text = ANY ((ARRAY['user'::character varying, 'assistant'::character varying])::text[]))),
    CONSTRAINT ai_messages_status_valid CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'running'::character varying, 'done'::character varying, 'failed'::character varying])::text[])))
);


--
-- Name: ai_messages_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.ai_messages_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: ai_messages_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.ai_messages_id_seq OWNED BY public.ai_messages.id;


--
-- Name: app_settings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.app_settings (
    id bigint NOT NULL,
    key character varying NOT NULL,
    value text,
    updated_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: app_settings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.app_settings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: app_settings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.app_settings_id_seq OWNED BY public.app_settings.id;


--
-- Name: ar_internal_metadata; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.ar_internal_metadata (
    key character varying NOT NULL,
    value character varying,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: audit_logs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.audit_logs (
    id bigint NOT NULL,
    user_id bigint,
    action character varying NOT NULL,
    subject_type character varying,
    subject_id bigint,
    metadata jsonb DEFAULT '{}'::jsonb NOT NULL,
    ip_address character varying,
    created_at timestamp(6) without time zone NOT NULL
);


--
-- Name: audit_logs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.audit_logs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: audit_logs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.audit_logs_id_seq OWNED BY public.audit_logs.id;


--
-- Name: dashboard_ai_summaries; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.dashboard_ai_summaries (
    id bigint NOT NULL,
    business character varying NOT NULL,
    card character varying NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    summary text,
    points jsonb DEFAULT '{}'::jsonb NOT NULL,
    usage jsonb DEFAULT '{}'::jsonb NOT NULL,
    provider character varying,
    model character varying,
    error text,
    generated_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT dashboard_ai_summaries_business_valid CHECK (((business)::text = ANY ((ARRAY['dtp'::character varying, 'gmbh'::character varying, 'all'::character varying])::text[]))),
    CONSTRAINT dashboard_ai_summaries_card_valid CHECK (((card)::text = ANY ((ARRAY['summary'::character varying, 'orders'::character varying, 'ageing'::character varying, 'vendors'::character varying, 'recommended'::character varying])::text[]))),
    CONSTRAINT dashboard_ai_summaries_status_valid CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'running'::character varying, 'done'::character varying, 'failed'::character varying])::text[])))
);


--
-- Name: dashboard_ai_summaries_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.dashboard_ai_summaries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: dashboard_ai_summaries_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.dashboard_ai_summaries_id_seq OWNED BY public.dashboard_ai_summaries.id;


--
-- Name: help_videos; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.help_videos (
    id bigint NOT NULL,
    topic character varying NOT NULL,
    title character varying,
    uploaded_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: help_videos_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.help_videos_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: help_videos_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.help_videos_id_seq OWNED BY public.help_videos.id;


--
-- Name: import_issues; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.import_issues (
    id bigint NOT NULL,
    filename character varying NOT NULL,
    excel_row integer NOT NULL,
    kind character varying NOT NULL,
    field character varying,
    message character varying NOT NULL,
    row_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    product_id bigint,
    vendor_product_id bigint,
    status character varying DEFAULT 'open'::character varying NOT NULL,
    resolution character varying,
    imported_by_id bigint,
    resolved_by_id bigint,
    resolved_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT import_issues_kind_valid CHECK (((kind)::text = ANY ((ARRAY['skipped'::character varying, 'unreadable'::character varying, 'vendor_details'::character varying, 'vendor_commodity'::character varying])::text[]))),
    CONSTRAINT import_issues_status_valid CHECK (((status)::text = ANY (ARRAY[('open'::character varying)::text, ('resolved'::character varying)::text, ('dismissed'::character varying)::text])))
);


--
-- Name: import_issues_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.import_issues_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: import_issues_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.import_issues_id_seq OWNED BY public.import_issues.id;


--
-- Name: invoice_allocations_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.invoice_allocations_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: invoice_allocations_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.invoice_allocations_id_seq OWNED BY public.invoice_allocations.id;


--
-- Name: invoices_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.invoices_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: invoices_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.invoices_id_seq OWNED BY public.invoices.id;


--
-- Name: manual_orders_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.manual_orders_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: manual_orders_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.manual_orders_id_seq OWNED BY public.manual_orders.id;


--
-- Name: moq_alerts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.moq_alerts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: moq_alerts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.moq_alerts_id_seq OWNED BY public.moq_alerts.id;


--
-- Name: notifications; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.notifications (
    id bigint NOT NULL,
    upload_batch_id bigint NOT NULL,
    kind character varying NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    recipients character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    subject character varying NOT NULL,
    change_count integer NOT NULL,
    attempts integer DEFAULT 0 NOT NULL,
    last_error text,
    last_attempt_at timestamp(6) without time zone,
    sent_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    provider_message_id character varying,
    address_change_count integer DEFAULT 0 NOT NULL,
    moq_alert_count integer DEFAULT 0 NOT NULL,
    ship_to_alert_count integer DEFAULT 0 NOT NULL,
    CONSTRAINT notifications_kind_valid CHECK (((kind)::text = ANY (ARRAY[('quantity_changes'::character varying)::text, ('address_changes'::character varying)::text, ('moq_alerts'::character varying)::text, ('ship_to_alerts'::character varying)::text]))),
    CONSTRAINT notifications_status_valid CHECK (((status)::text = ANY (ARRAY[('pending'::character varying)::text, ('sent'::character varying)::text, ('failed'::character varying)::text])))
);


--
-- Name: notifications_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.notifications_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: notifications_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.notifications_id_seq OWNED BY public.notifications.id;


--
-- Name: order_deliveries_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.order_deliveries_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: order_deliveries_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.order_deliveries_id_seq OWNED BY public.order_deliveries.id;


--
-- Name: order_firm_dates_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.order_firm_dates_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: order_firm_dates_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.order_firm_dates_id_seq OWNED BY public.order_firm_dates.id;


--
-- Name: order_merges; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.order_merges (
    id bigint NOT NULL,
    anchor_key character varying(64) NOT NULL,
    member_key character varying(64) NOT NULL,
    group_key character varying NOT NULL,
    added_by_id bigint NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    kind character varying DEFAULT 'added'::character varying NOT NULL,
    CONSTRAINT order_merges_kind_valid CHECK (((kind)::text = ANY (ARRAY[('added'::character varying)::text, ('removed'::character varying)::text])))
);


--
-- Name: order_merges_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.order_merges_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: order_merges_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.order_merges_id_seq OWNED BY public.order_merges.id;


--
-- Name: order_rows_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.order_rows_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: order_rows_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.order_rows_id_seq OWNED BY public.order_rows.id;


--
-- Name: order_snapshot_rows; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.order_snapshot_rows (
    id bigint NOT NULL,
    upload_batch_id bigint NOT NULL,
    business_key_hash character varying(64) NOT NULL,
    ship_to_location character varying NOT NULL,
    order_type character varying NOT NULL,
    po_number character varying NOT NULL,
    po_line_number character varying NOT NULL,
    part_number character varying NOT NULL,
    ship_date date NOT NULL,
    commodity_type character varying,
    qty numeric(15,3),
    previous_qty numeric(15,3),
    effective_qty numeric(15,3),
    quantity_source character varying NOT NULL,
    current_release_number character varying,
    current_release_date character varying,
    source_row_numbers integer[] DEFAULT '{}'::integer[] NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    due_date date,
    unit character varying,
    plant_code character varying,
    last_asn_qty numeric(15,3),
    last_asn_date date,
    last_receipt_qty numeric(15,3),
    last_receipt_date date,
    last_packing_list_number character varying,
    crossdock_location character varying,
    dock_number character varying,
    supplier_part_number character varying,
    last_released_date date,
    last_updated_date date,
    details_loaded boolean DEFAULT false NOT NULL,
    CONSTRAINT order_snapshot_rows_effective_qty_consistent CHECK ((((quantity_source)::text = 'unknown'::text) = (effective_qty IS NULL))),
    CONSTRAINT order_snapshot_rows_quantities_non_negative CHECK ((((qty IS NULL) OR (qty >= (0)::numeric)) AND ((previous_qty IS NULL) OR (previous_qty >= (0)::numeric)) AND ((effective_qty IS NULL) OR (effective_qty >= (0)::numeric)))),
    CONSTRAINT order_snapshot_rows_quantity_source_valid CHECK (((quantity_source)::text = ANY (ARRAY[('qty'::character varying)::text, ('previous_qty'::character varying)::text, ('unknown'::character varying)::text])))
);


--
-- Name: order_snapshot_rows_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.order_snapshot_rows_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: order_snapshot_rows_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.order_snapshot_rows_id_seq OWNED BY public.order_snapshot_rows.id;


--
-- Name: part_ai_insights; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.part_ai_insights (
    id bigint NOT NULL,
    part_number character varying NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    summary text,
    points jsonb DEFAULT '[]'::jsonb NOT NULL,
    usage jsonb DEFAULT '{}'::jsonb NOT NULL,
    provider character varying,
    model character varying,
    error text,
    generated_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT part_ai_insights_status_valid CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'running'::character varying, 'done'::character varying, 'failed'::character varying])::text[])))
);


--
-- Name: part_ai_insights_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.part_ai_insights_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: part_ai_insights_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.part_ai_insights_id_seq OWNED BY public.part_ai_insights.id;


--
-- Name: price_changes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.price_changes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: price_changes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.price_changes_id_seq OWNED BY public.price_changes.id;


--
-- Name: product_conflicts; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.product_conflicts (
    id bigint NOT NULL,
    product_id bigint NOT NULL,
    upload_batch_id bigint,
    existing_commodity_type character varying,
    incoming_commodity_type character varying NOT NULL,
    status character varying DEFAULT 'open'::character varying NOT NULL,
    resolution character varying,
    resolved_by_id bigint,
    resolved_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT product_conflicts_resolution_valid CHECK (((resolution IS NULL) OR ((resolution)::text = ANY (ARRAY[('kept_existing'::character varying)::text, ('accepted_incoming'::character varying)::text])))),
    CONSTRAINT product_conflicts_status_valid CHECK (((status)::text = ANY (ARRAY[('open'::character varying)::text, ('resolved'::character varying)::text])))
);


--
-- Name: product_conflicts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.product_conflicts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: product_conflicts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.product_conflicts_id_seq OWNED BY public.product_conflicts.id;


--
-- Name: products_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.products_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: products_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.products_id_seq OWNED BY public.products.id;


--
-- Name: purchase_issues; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.purchase_issues (
    id bigint NOT NULL,
    vendor_po_import_id bigint NOT NULL,
    business character varying NOT NULL,
    excel_row integer,
    reason_kind character varying NOT NULL,
    reason text NOT NULL,
    row_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    status character varying DEFAULT 'open'::character varying NOT NULL,
    resolution character varying,
    resolved_by_id bigint,
    resolved_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    fingerprint character varying(64),
    CONSTRAINT purchase_issues_status_valid CHECK (((status)::text = ANY (ARRAY[('open'::character varying)::text, ('resolved'::character varying)::text, ('dismissed'::character varying)::text])))
);


--
-- Name: purchase_issues_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.purchase_issues_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: purchase_issues_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.purchase_issues_id_seq OWNED BY public.purchase_issues.id;


--
-- Name: quantity_changes_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.quantity_changes_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: quantity_changes_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.quantity_changes_id_seq OWNED BY public.quantity_changes.id;


--
-- Name: rfq_categories; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_categories (
    id bigint NOT NULL,
    name character varying NOT NULL,
    keywords character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL
);


--
-- Name: rfq_categories_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_categories_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_categories_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_categories_id_seq OWNED BY public.rfq_categories.id;


--
-- Name: rfq_commodities; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_commodities (
    id bigint NOT NULL,
    letter character varying(1) NOT NULL,
    name character varying NOT NULL,
    keywords character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT rfq_commodities_letter_valid CHECK (((letter)::text ~ '^[A-HJ-NP-Z]$'::text))
);


--
-- Name: rfq_commodities_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_commodities_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_commodities_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_commodities_id_seq OWNED BY public.rfq_commodities.id;


--
-- Name: rfq_drawing_standards; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_drawing_standards (
    id bigint NOT NULL,
    rfq_drawing_id bigint NOT NULL,
    rfq_standard_id bigint NOT NULL,
    reference character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    requirement text,
    requirement_manual boolean DEFAULT false NOT NULL
);


--
-- Name: rfq_drawing_standards_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_drawing_standards_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_drawing_standards_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_drawing_standards_id_seq OWNED BY public.rfq_drawing_standards.id;


--
-- Name: rfq_drawings; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_drawings (
    id bigint NOT NULL,
    rfq_line_id bigint NOT NULL,
    filename character varying NOT NULL,
    byte_size bigint DEFAULT 0 NOT NULL,
    checksum character varying,
    downloaded_at timestamp(6) without time zone NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    sanitise_status character varying DEFAULT 'none'::character varying NOT NULL,
    sanitise_warnings jsonb DEFAULT '[]'::jsonb NOT NULL,
    sanitised_filename character varying,
    sanitised_at timestamp(6) without time zone,
    sanitised_by_id bigint,
    CONSTRAINT rfq_drawings_sanitise_status_valid CHECK (((sanitise_status)::text = ANY ((ARRAY['none'::character varying, 'ready'::character varying, 'approved'::character varying, 'rejected'::character varying])::text[])))
);


--
-- Name: rfq_drawings_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_drawings_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_drawings_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_drawings_id_seq OWNED BY public.rfq_drawings.id;


--
-- Name: rfq_dumps; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_dumps (
    id bigint NOT NULL,
    entity character varying NOT NULL,
    source character varying NOT NULL,
    original_filename character varying NOT NULL,
    rows_count integer DEFAULT 0 NOT NULL,
    rfqs_count integer DEFAULT 0 NOT NULL,
    new_count integer DEFAULT 0 NOT NULL,
    due_changed_count integer DEFAULT 0 NOT NULL,
    closed_count integer DEFAULT 0 NOT NULL,
    uploaded_by_id bigint,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT rfq_dumps_entity_valid CHECK (((entity)::text = ANY ((ARRAY['india'::character varying, 'inc'::character varying])::text[]))),
    CONSTRAINT rfq_dumps_source_valid CHECK (((source)::text = ANY ((ARRAY['jdsn'::character varying, 'upload'::character varying])::text[])))
);


--
-- Name: rfq_dumps_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_dumps_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_dumps_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_dumps_id_seq OWNED BY public.rfq_dumps.id;


--
-- Name: rfq_lines; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_lines (
    id bigint NOT NULL,
    rfq_id bigint NOT NULL,
    quote_number character varying NOT NULL,
    part_number character varying,
    revision character varying,
    description text,
    unit character varying,
    eau numeric(15,3),
    usage character varying,
    moq numeric(15,3),
    first_use_date date,
    buyer text,
    request_purpose character varying,
    parts_usage_type character varying,
    line_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    popup_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    listed boolean DEFAULT true NOT NULL,
    drawing_status character varying DEFAULT 'unknown'::character varying NOT NULL,
    drawing_checked_at timestamp(6) without time zone,
    comment_status character varying,
    comment_requested_by_id bigint,
    comment_requested_at timestamp(6) without time zone,
    comment_posted_at timestamp(6) without time zone,
    comment_error text,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    commodity_letter character varying(1),
    commodity_manual boolean DEFAULT false NOT NULL,
    sash_pn character varying,
    sash_pn_source character varying,
    sash_pn_note text,
    shop_url character varying,
    shop_description character varying,
    shop_checked_at timestamp(6) without time zone,
    online_price numeric(15,4),
    price_currency character varying(3),
    price_source character varying,
    price_note text,
    price_entered_by_id bigint,
    price_entered_at timestamp(6) without time zone,
    sash_moq numeric(15,3),
    sash_price numeric(15,4),
    sash_tooling_cost numeric(15,2),
    decision character varying,
    decision_by_id bigint,
    decision_at timestamp(6) without time zone,
    decision_auto boolean DEFAULT false NOT NULL,
    price_looked_up_at timestamp(6) without time zone,
    sash_entered_by_id bigint,
    sash_entered_at timestamp(6) without time zone,
    quoted_vendor_id bigint,
    sash_pn_copied boolean DEFAULT false NOT NULL,
    weight numeric(12,4),
    weight_unit character varying(3),
    weight_source character varying,
    weight_url character varying,
    weight_entered_by_id bigint,
    weight_at timestamp(6) without time zone,
    supplier_price numeric(15,4),
    supplier_price_currency character varying(3),
    supplier_price_by_id bigint,
    supplier_price_at timestamp(6) without time zone,
    internal_comment text,
    internal_comment_by_id bigint,
    internal_comment_at timestamp(6) without time zone,
    CONSTRAINT rfq_lines_comment_status_valid CHECK (((comment_status IS NULL) OR ((comment_status)::text = ANY ((ARRAY['queued'::character varying, 'posted'::character varying, 'failed'::character varying])::text[])))),
    CONSTRAINT rfq_lines_decision_valid CHECK (((decision IS NULL) OR ((decision)::text = ANY ((ARRAY['quote'::character varying, 'nq'::character varying])::text[])))),
    CONSTRAINT rfq_lines_drawing_status_valid CHECK (((drawing_status)::text = ANY ((ARRAY['unknown'::character varying, 'found'::character varying, 'none'::character varying])::text[]))),
    CONSTRAINT rfq_lines_price_source_valid CHECK (((price_source IS NULL) OR ((price_source)::text = ANY ((ARRAY['deere_shop'::character varying, 'rdo'::character varying, 'aftermarket'::character varying, 'other_country'::character varying])::text[])))),
    CONSTRAINT rfq_lines_sash_pn_source_valid CHECK (((sash_pn_source IS NULL) OR ((sash_pn_source)::text = ANY ((ARRAY['product'::character varying, 'rule'::character varying, 'manual'::character varying])::text[]))))
);


--
-- Name: rfq_lines_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_lines_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_lines_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_lines_id_seq OWNED BY public.rfq_lines.id;


--
-- Name: rfq_standards; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_standards (
    id bigint NOT NULL,
    code character varying NOT NULL,
    prefix character varying NOT NULL,
    status character varying DEFAULT 'pending'::character varying NOT NULL,
    description character varying,
    published_on date,
    fetched_at timestamp(6) without time zone,
    error text,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    CONSTRAINT rfq_standards_status_valid CHECK (((status)::text = ANY ((ARRAY['pending'::character varying, 'active'::character varying, 'withdrawn'::character varying, 'not_found'::character varying, 'failed'::character varying, 'drawing_practice'::character varying])::text[])))
);


--
-- Name: rfq_standards_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_standards_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_standards_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_standards_id_seq OWNED BY public.rfq_standards.id;


--
-- Name: rfq_supplier_sends; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfq_supplier_sends (
    id bigint NOT NULL,
    rfq_line_id bigint NOT NULL,
    vendor_id bigint NOT NULL,
    sent_by_id bigint,
    sent_at timestamp(6) without time zone NOT NULL,
    batch character varying NOT NULL,
    sash_pn character varying NOT NULL,
    category character varying,
    eau numeric(15,3),
    unit character varying,
    files jsonb DEFAULT '[]'::jsonb NOT NULL,
    recipients character varying NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    subject character varying,
    cc character varying,
    intro text,
    closing text,
    removed_files jsonb DEFAULT '[]'::jsonb NOT NULL,
    reply_to character varying,
    company_intro boolean DEFAULT false NOT NULL
);


--
-- Name: rfq_supplier_sends_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfq_supplier_sends_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfq_supplier_sends_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfq_supplier_sends_id_seq OWNED BY public.rfq_supplier_sends.id;


--
-- Name: rfqs; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.rfqs (
    id bigint NOT NULL,
    entity character varying NOT NULL,
    rfq_number character varying NOT NULL,
    description text,
    program character varying,
    part_numbers character varying[] DEFAULT '{}'::character varying[] NOT NULL,
    units text,
    rfq_type character varying,
    request_purpose character varying,
    quote_status character varying,
    due_date date,
    previous_due_date date,
    due_date_changed_at timestamp(6) without time zone,
    part_category character varying,
    quote_submitted boolean DEFAULT false NOT NULL,
    quote_submitted_at timestamp(6) without time zone,
    quote_submitted_by_id bigint,
    open boolean DEFAULT true NOT NULL,
    closed_at timestamp(6) without time zone,
    new_in_dump_id bigint,
    due_changed_in_dump_id bigint,
    last_dump_id bigint,
    row_data jsonb DEFAULT '{}'::jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    details_synced_at timestamp(6) without time zone,
    details_error text,
    archived_at timestamp(6) without time zone,
    decision_reminded_on date,
    decision_reminders_count integer DEFAULT 0 NOT NULL,
    quote_submitted_changed_at timestamp(6) without time zone,
    quote_submitted_changed_by_id bigint,
    quote_submitted_undo jsonb,
    details_tried_at timestamp(6) without time zone,
    CONSTRAINT rfqs_entity_valid CHECK (((entity)::text = ANY ((ARRAY['india'::character varying, 'inc'::character varying])::text[])))
);


--
-- Name: rfqs_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.rfqs_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: rfqs_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.rfqs_id_seq OWNED BY public.rfqs.id;


--
-- Name: schema_migrations; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.schema_migrations (
    version character varying NOT NULL
);


--
-- Name: upload_batches_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.upload_batches_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: upload_batches_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.upload_batches_id_seq OWNED BY public.upload_batches.id;


--
-- Name: users; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.users (
    id bigint NOT NULL,
    email character varying NOT NULL,
    name character varying NOT NULL,
    password_digest character varying NOT NULL,
    role character varying NOT NULL,
    active boolean DEFAULT true NOT NULL,
    last_login_at timestamp(6) without time zone,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    notifications_seen_at timestamp(6) without time zone,
    must_change_password boolean DEFAULT false NOT NULL,
    password_changed_at timestamp(6) without time zone,
    created_by_id bigint,
    deleted_at timestamp(6) without time zone,
    permissions jsonb DEFAULT '{}'::jsonb NOT NULL,
    configurable jsonb DEFAULT '{}'::jsonb NOT NULL,
    read_notification_ids jsonb DEFAULT '[]'::jsonb NOT NULL,
    deere_sync_alerts boolean DEFAULT false NOT NULL,
    last_login_ip character varying(45),
    rfq_access boolean DEFAULT false NOT NULL,
    assistant_access boolean DEFAULT false NOT NULL,
    rfq_reminders boolean DEFAULT false NOT NULL,
    CONSTRAINT users_role_valid CHECK (((role)::text = ANY (ARRAY[('admin'::character varying)::text, ('warehouse_manager'::character varying)::text, ('employee'::character varying)::text])))
);


--
-- Name: users_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.users_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: users_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.users_id_seq OWNED BY public.users.id;


--
-- Name: vendor_order_number_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendor_order_number_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendor_order_placements_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendor_order_placements_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendor_order_placements_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.vendor_order_placements_id_seq OWNED BY public.vendor_order_placements.id;


--
-- Name: vendor_order_receipts_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendor_order_receipts_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendor_order_receipts_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.vendor_order_receipts_id_seq OWNED BY public.vendor_order_receipts.id;


--
-- Name: vendor_orders_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendor_orders_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendor_orders_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.vendor_orders_id_seq OWNED BY public.vendor_orders.id;


--
-- Name: vendor_po_imports; Type: TABLE; Schema: public; Owner: -
--

CREATE TABLE public.vendor_po_imports (
    id bigint NOT NULL,
    business character varying NOT NULL,
    original_filename character varying NOT NULL,
    uploaded_by_id bigint NOT NULL,
    rows_count integer DEFAULT 0 NOT NULL,
    created_count integer DEFAULT 0 NOT NULL,
    skipped jsonb DEFAULT '[]'::jsonb NOT NULL,
    created_at timestamp(6) without time zone NOT NULL,
    updated_at timestamp(6) without time zone NOT NULL,
    kind character varying DEFAULT 'orders'::character varying NOT NULL,
    conflicts jsonb DEFAULT '[]'::jsonb NOT NULL,
    line_totals jsonb DEFAULT '{}'::jsonb NOT NULL,
    CONSTRAINT vendor_po_imports_kind_valid CHECK (((kind)::text = ANY (ARRAY[('orders'::character varying)::text, ('received'::character varying)::text])))
);


--
-- Name: vendor_po_imports_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendor_po_imports_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendor_po_imports_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.vendor_po_imports_id_seq OWNED BY public.vendor_po_imports.id;


--
-- Name: vendor_products_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendor_products_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendor_products_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.vendor_products_id_seq OWNED BY public.vendor_products.id;


--
-- Name: vendors_id_seq; Type: SEQUENCE; Schema: public; Owner: -
--

CREATE SEQUENCE public.vendors_id_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


--
-- Name: vendors_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: -
--

ALTER SEQUENCE public.vendors_id_seq OWNED BY public.vendors.id;


--
-- Name: active_storage_attachments id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments ALTER COLUMN id SET DEFAULT nextval('public.active_storage_attachments_id_seq'::regclass);


--
-- Name: active_storage_blobs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs ALTER COLUMN id SET DEFAULT nextval('public.active_storage_blobs_id_seq'::regclass);


--
-- Name: active_storage_variant_records id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records ALTER COLUMN id SET DEFAULT nextval('public.active_storage_variant_records_id_seq'::regclass);


--
-- Name: address_changes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.address_changes ALTER COLUMN id SET DEFAULT nextval('public.address_changes_id_seq'::regclass);


--
-- Name: ageing_digests id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_digests ALTER COLUMN id SET DEFAULT nextval('public.ageing_digests_id_seq'::regclass);


--
-- Name: ageing_notifications id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_notifications ALTER COLUMN id SET DEFAULT nextval('public.ageing_notifications_id_seq'::regclass);


--
-- Name: ai_conversations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_conversations ALTER COLUMN id SET DEFAULT nextval('public.ai_conversations_id_seq'::regclass);


--
-- Name: ai_messages id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_messages ALTER COLUMN id SET DEFAULT nextval('public.ai_messages_id_seq'::regclass);


--
-- Name: app_settings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_settings ALTER COLUMN id SET DEFAULT nextval('public.app_settings_id_seq'::regclass);


--
-- Name: audit_logs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs ALTER COLUMN id SET DEFAULT nextval('public.audit_logs_id_seq'::regclass);


--
-- Name: dashboard_ai_summaries id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dashboard_ai_summaries ALTER COLUMN id SET DEFAULT nextval('public.dashboard_ai_summaries_id_seq'::regclass);


--
-- Name: help_videos id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.help_videos ALTER COLUMN id SET DEFAULT nextval('public.help_videos_id_seq'::regclass);


--
-- Name: import_issues id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_issues ALTER COLUMN id SET DEFAULT nextval('public.import_issues_id_seq'::regclass);


--
-- Name: invoice_allocations id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoice_allocations ALTER COLUMN id SET DEFAULT nextval('public.invoice_allocations_id_seq'::regclass);


--
-- Name: invoices id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices ALTER COLUMN id SET DEFAULT nextval('public.invoices_id_seq'::regclass);


--
-- Name: manual_orders id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manual_orders ALTER COLUMN id SET DEFAULT nextval('public.manual_orders_id_seq'::regclass);


--
-- Name: moq_alerts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.moq_alerts ALTER COLUMN id SET DEFAULT nextval('public.moq_alerts_id_seq'::regclass);


--
-- Name: notifications id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications ALTER COLUMN id SET DEFAULT nextval('public.notifications_id_seq'::regclass);


--
-- Name: order_deliveries id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_deliveries ALTER COLUMN id SET DEFAULT nextval('public.order_deliveries_id_seq'::regclass);


--
-- Name: order_firm_dates id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_firm_dates ALTER COLUMN id SET DEFAULT nextval('public.order_firm_dates_id_seq'::regclass);


--
-- Name: order_merges id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_merges ALTER COLUMN id SET DEFAULT nextval('public.order_merges_id_seq'::regclass);


--
-- Name: order_rows id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_rows ALTER COLUMN id SET DEFAULT nextval('public.order_rows_id_seq'::regclass);


--
-- Name: order_snapshot_rows id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_snapshot_rows ALTER COLUMN id SET DEFAULT nextval('public.order_snapshot_rows_id_seq'::regclass);


--
-- Name: part_ai_insights id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.part_ai_insights ALTER COLUMN id SET DEFAULT nextval('public.part_ai_insights_id_seq'::regclass);


--
-- Name: price_changes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_changes ALTER COLUMN id SET DEFAULT nextval('public.price_changes_id_seq'::regclass);


--
-- Name: product_conflicts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_conflicts ALTER COLUMN id SET DEFAULT nextval('public.product_conflicts_id_seq'::regclass);


--
-- Name: products id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products ALTER COLUMN id SET DEFAULT nextval('public.products_id_seq'::regclass);


--
-- Name: purchase_issues id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.purchase_issues ALTER COLUMN id SET DEFAULT nextval('public.purchase_issues_id_seq'::regclass);


--
-- Name: quantity_changes id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes ALTER COLUMN id SET DEFAULT nextval('public.quantity_changes_id_seq'::regclass);


--
-- Name: rfq_categories id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_categories ALTER COLUMN id SET DEFAULT nextval('public.rfq_categories_id_seq'::regclass);


--
-- Name: rfq_commodities id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_commodities ALTER COLUMN id SET DEFAULT nextval('public.rfq_commodities_id_seq'::regclass);


--
-- Name: rfq_drawing_standards id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawing_standards ALTER COLUMN id SET DEFAULT nextval('public.rfq_drawing_standards_id_seq'::regclass);


--
-- Name: rfq_drawings id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawings ALTER COLUMN id SET DEFAULT nextval('public.rfq_drawings_id_seq'::regclass);


--
-- Name: rfq_dumps id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_dumps ALTER COLUMN id SET DEFAULT nextval('public.rfq_dumps_id_seq'::regclass);


--
-- Name: rfq_lines id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines ALTER COLUMN id SET DEFAULT nextval('public.rfq_lines_id_seq'::regclass);


--
-- Name: rfq_standards id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_standards ALTER COLUMN id SET DEFAULT nextval('public.rfq_standards_id_seq'::regclass);


--
-- Name: rfq_supplier_sends id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_supplier_sends ALTER COLUMN id SET DEFAULT nextval('public.rfq_supplier_sends_id_seq'::regclass);


--
-- Name: rfqs id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfqs ALTER COLUMN id SET DEFAULT nextval('public.rfqs_id_seq'::regclass);


--
-- Name: upload_batches id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.upload_batches ALTER COLUMN id SET DEFAULT nextval('public.upload_batches_id_seq'::regclass);


--
-- Name: users id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users ALTER COLUMN id SET DEFAULT nextval('public.users_id_seq'::regclass);


--
-- Name: vendor_order_placements id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements ALTER COLUMN id SET DEFAULT nextval('public.vendor_order_placements_id_seq'::regclass);


--
-- Name: vendor_order_receipts id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_receipts ALTER COLUMN id SET DEFAULT nextval('public.vendor_order_receipts_id_seq'::regclass);


--
-- Name: vendor_orders id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_orders ALTER COLUMN id SET DEFAULT nextval('public.vendor_orders_id_seq'::regclass);


--
-- Name: vendor_po_imports id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_po_imports ALTER COLUMN id SET DEFAULT nextval('public.vendor_po_imports_id_seq'::regclass);


--
-- Name: vendor_products id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_products ALTER COLUMN id SET DEFAULT nextval('public.vendor_products_id_seq'::regclass);


--
-- Name: vendors id; Type: DEFAULT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendors ALTER COLUMN id SET DEFAULT nextval('public.vendors_id_seq'::regclass);


--
-- Name: active_storage_attachments active_storage_attachments_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT active_storage_attachments_pkey PRIMARY KEY (id);


--
-- Name: active_storage_blobs active_storage_blobs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_blobs
    ADD CONSTRAINT active_storage_blobs_pkey PRIMARY KEY (id);


--
-- Name: active_storage_variant_records active_storage_variant_records_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT active_storage_variant_records_pkey PRIMARY KEY (id);


--
-- Name: address_changes address_changes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.address_changes
    ADD CONSTRAINT address_changes_pkey PRIMARY KEY (id);


--
-- Name: ageing_digests ageing_digests_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_digests
    ADD CONSTRAINT ageing_digests_pkey PRIMARY KEY (id);


--
-- Name: ageing_notifications ageing_notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_notifications
    ADD CONSTRAINT ageing_notifications_pkey PRIMARY KEY (id);


--
-- Name: ai_conversations ai_conversations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_conversations
    ADD CONSTRAINT ai_conversations_pkey PRIMARY KEY (id);


--
-- Name: ai_messages ai_messages_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_messages
    ADD CONSTRAINT ai_messages_pkey PRIMARY KEY (id);


--
-- Name: app_settings app_settings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_settings
    ADD CONSTRAINT app_settings_pkey PRIMARY KEY (id);


--
-- Name: ar_internal_metadata ar_internal_metadata_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ar_internal_metadata
    ADD CONSTRAINT ar_internal_metadata_pkey PRIMARY KEY (key);


--
-- Name: audit_logs audit_logs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT audit_logs_pkey PRIMARY KEY (id);


--
-- Name: dashboard_ai_summaries dashboard_ai_summaries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.dashboard_ai_summaries
    ADD CONSTRAINT dashboard_ai_summaries_pkey PRIMARY KEY (id);


--
-- Name: help_videos help_videos_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.help_videos
    ADD CONSTRAINT help_videos_pkey PRIMARY KEY (id);


--
-- Name: import_issues import_issues_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_issues
    ADD CONSTRAINT import_issues_pkey PRIMARY KEY (id);


--
-- Name: invoice_allocations invoice_allocations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoice_allocations
    ADD CONSTRAINT invoice_allocations_pkey PRIMARY KEY (id);


--
-- Name: invoices invoices_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices
    ADD CONSTRAINT invoices_pkey PRIMARY KEY (id);


--
-- Name: manual_orders manual_orders_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manual_orders
    ADD CONSTRAINT manual_orders_pkey PRIMARY KEY (id);


--
-- Name: moq_alerts moq_alerts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.moq_alerts
    ADD CONSTRAINT moq_alerts_pkey PRIMARY KEY (id);


--
-- Name: notifications notifications_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT notifications_pkey PRIMARY KEY (id);


--
-- Name: order_deliveries order_deliveries_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_deliveries
    ADD CONSTRAINT order_deliveries_pkey PRIMARY KEY (id);


--
-- Name: order_firm_dates order_firm_dates_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_firm_dates
    ADD CONSTRAINT order_firm_dates_pkey PRIMARY KEY (id);


--
-- Name: order_merges order_merges_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_merges
    ADD CONSTRAINT order_merges_pkey PRIMARY KEY (id);


--
-- Name: order_rows order_rows_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_rows
    ADD CONSTRAINT order_rows_pkey PRIMARY KEY (id);


--
-- Name: order_snapshot_rows order_snapshot_rows_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_snapshot_rows
    ADD CONSTRAINT order_snapshot_rows_pkey PRIMARY KEY (id);


--
-- Name: part_ai_insights part_ai_insights_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.part_ai_insights
    ADD CONSTRAINT part_ai_insights_pkey PRIMARY KEY (id);


--
-- Name: price_changes price_changes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_changes
    ADD CONSTRAINT price_changes_pkey PRIMARY KEY (id);


--
-- Name: product_conflicts product_conflicts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_conflicts
    ADD CONSTRAINT product_conflicts_pkey PRIMARY KEY (id);


--
-- Name: products products_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT products_pkey PRIMARY KEY (id);


--
-- Name: purchase_issues purchase_issues_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.purchase_issues
    ADD CONSTRAINT purchase_issues_pkey PRIMARY KEY (id);


--
-- Name: quantity_changes quantity_changes_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT quantity_changes_pkey PRIMARY KEY (id);


--
-- Name: rfq_categories rfq_categories_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_categories
    ADD CONSTRAINT rfq_categories_pkey PRIMARY KEY (id);


--
-- Name: rfq_commodities rfq_commodities_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_commodities
    ADD CONSTRAINT rfq_commodities_pkey PRIMARY KEY (id);


--
-- Name: rfq_drawing_standards rfq_drawing_standards_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawing_standards
    ADD CONSTRAINT rfq_drawing_standards_pkey PRIMARY KEY (id);


--
-- Name: rfq_drawings rfq_drawings_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawings
    ADD CONSTRAINT rfq_drawings_pkey PRIMARY KEY (id);


--
-- Name: rfq_dumps rfq_dumps_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_dumps
    ADD CONSTRAINT rfq_dumps_pkey PRIMARY KEY (id);


--
-- Name: rfq_lines rfq_lines_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT rfq_lines_pkey PRIMARY KEY (id);


--
-- Name: rfq_standards rfq_standards_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_standards
    ADD CONSTRAINT rfq_standards_pkey PRIMARY KEY (id);


--
-- Name: rfq_supplier_sends rfq_supplier_sends_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_supplier_sends
    ADD CONSTRAINT rfq_supplier_sends_pkey PRIMARY KEY (id);


--
-- Name: rfqs rfqs_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfqs
    ADD CONSTRAINT rfqs_pkey PRIMARY KEY (id);


--
-- Name: schema_migrations schema_migrations_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.schema_migrations
    ADD CONSTRAINT schema_migrations_pkey PRIMARY KEY (version);


--
-- Name: upload_batches upload_batches_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.upload_batches
    ADD CONSTRAINT upload_batches_pkey PRIMARY KEY (id);


--
-- Name: users users_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT users_pkey PRIMARY KEY (id);


--
-- Name: vendor_order_placements vendor_order_placements_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements
    ADD CONSTRAINT vendor_order_placements_pkey PRIMARY KEY (id);


--
-- Name: vendor_order_receipts vendor_order_receipts_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_receipts
    ADD CONSTRAINT vendor_order_receipts_pkey PRIMARY KEY (id);


--
-- Name: vendor_orders vendor_orders_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_orders
    ADD CONSTRAINT vendor_orders_pkey PRIMARY KEY (id);


--
-- Name: vendor_po_imports vendor_po_imports_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_po_imports
    ADD CONSTRAINT vendor_po_imports_pkey PRIMARY KEY (id);


--
-- Name: vendor_products vendor_products_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_products
    ADD CONSTRAINT vendor_products_pkey PRIMARY KEY (id);


--
-- Name: vendors vendors_pkey; Type: CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendors
    ADD CONSTRAINT vendors_pkey PRIMARY KEY (id);


--
-- Name: idx_on_rfq_drawing_id_rfq_standard_id_d15ad08a80; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX idx_on_rfq_drawing_id_rfq_standard_id_d15ad08a80 ON public.rfq_drawing_standards USING btree (rfq_drawing_id, rfq_standard_id);


--
-- Name: index_active_storage_attachments_on_blob_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_active_storage_attachments_on_blob_id ON public.active_storage_attachments USING btree (blob_id);


--
-- Name: index_active_storage_attachments_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_attachments_uniqueness ON public.active_storage_attachments USING btree (record_type, record_id, name, blob_id);


--
-- Name: index_active_storage_blobs_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_blobs_on_key ON public.active_storage_blobs USING btree (key);


--
-- Name: index_active_storage_variant_records_uniqueness; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_active_storage_variant_records_uniqueness ON public.active_storage_variant_records USING btree (blob_id, variation_digest);


--
-- Name: index_address_changes_on_batch_and_row; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_address_changes_on_batch_and_row ON public.address_changes USING btree (upload_batch_id, order_row_id);


--
-- Name: index_address_changes_on_manual_order_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_address_changes_on_manual_order_id ON public.address_changes USING btree (manual_order_id);


--
-- Name: index_address_changes_on_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_address_changes_on_order_row_id ON public.address_changes USING btree (order_row_id);


--
-- Name: index_address_changes_on_previous_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_address_changes_on_previous_order_row_id ON public.address_changes USING btree (previous_order_row_id);


--
-- Name: index_address_changes_on_previous_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_address_changes_on_previous_upload_batch_id ON public.address_changes USING btree (previous_upload_batch_id);


--
-- Name: index_ageing_digests_on_mode_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ageing_digests_on_mode_and_created_at ON public.ageing_digests USING btree (mode, created_at);


--
-- Name: index_ageing_digests_on_requested_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ageing_digests_on_requested_by_id ON public.ageing_digests USING btree (requested_by_id);


--
-- Name: index_ageing_digests_on_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ageing_digests_on_upload_batch_id ON public.ageing_digests USING btree (upload_batch_id);


--
-- Name: index_ageing_notifications_on_ageing_digest_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ageing_notifications_on_ageing_digest_id ON public.ageing_notifications USING btree (ageing_digest_id);


--
-- Name: index_ageing_notifications_on_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ageing_notifications_on_order_row_id ON public.ageing_notifications USING btree (order_row_id);


--
-- Name: index_ageing_notifications_on_order_snapshot_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ageing_notifications_on_order_snapshot_row_id ON public.ageing_notifications USING btree (order_snapshot_row_id);


--
-- Name: index_ageing_notifications_once_per_threshold; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_ageing_notifications_once_per_threshold ON public.ageing_notifications USING btree (business_key_hash, threshold);


--
-- Name: index_ai_conversations_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ai_conversations_on_user_id ON public.ai_conversations USING btree (user_id);


--
-- Name: index_ai_conversations_on_user_id_and_updated_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ai_conversations_on_user_id_and_updated_at ON public.ai_conversations USING btree (user_id, updated_at);


--
-- Name: index_ai_messages_on_ai_conversation_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_ai_messages_on_ai_conversation_id ON public.ai_messages USING btree (ai_conversation_id);


--
-- Name: index_app_settings_on_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_app_settings_on_key ON public.app_settings USING btree (key);


--
-- Name: index_app_settings_on_updated_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_app_settings_on_updated_by_id ON public.app_settings USING btree (updated_by_id);


--
-- Name: index_audit_logs_on_action_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_logs_on_action_and_created_at ON public.audit_logs USING btree (action, created_at);


--
-- Name: index_audit_logs_on_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_logs_on_created_at ON public.audit_logs USING btree (created_at);


--
-- Name: index_audit_logs_on_subject_type_and_subject_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_logs_on_subject_type_and_subject_id ON public.audit_logs USING btree (subject_type, subject_id);


--
-- Name: index_audit_logs_on_user_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_audit_logs_on_user_id ON public.audit_logs USING btree (user_id);


--
-- Name: index_dashboard_ai_summaries_on_business_and_card; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_dashboard_ai_summaries_on_business_and_card ON public.dashboard_ai_summaries USING btree (business, card);


--
-- Name: index_help_videos_on_topic; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_help_videos_on_topic ON public.help_videos USING btree (topic);


--
-- Name: index_help_videos_on_uploaded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_help_videos_on_uploaded_by_id ON public.help_videos USING btree (uploaded_by_id);


--
-- Name: index_import_issues_on_imported_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_import_issues_on_imported_by_id ON public.import_issues USING btree (imported_by_id);


--
-- Name: index_import_issues_on_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_import_issues_on_product_id ON public.import_issues USING btree (product_id);


--
-- Name: index_import_issues_on_resolved_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_import_issues_on_resolved_by_id ON public.import_issues USING btree (resolved_by_id);


--
-- Name: index_import_issues_on_status_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_import_issues_on_status_and_created_at ON public.import_issues USING btree (status, created_at);


--
-- Name: index_import_issues_on_vendor_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_import_issues_on_vendor_product_id ON public.import_issues USING btree (vendor_product_id);


--
-- Name: index_invoice_allocations_on_invoice_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invoice_allocations_on_invoice_id ON public.invoice_allocations USING btree (invoice_id);


--
-- Name: index_invoice_allocations_on_manual_order_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invoice_allocations_on_manual_order_id ON public.invoice_allocations USING btree (manual_order_id);


--
-- Name: index_invoice_allocations_on_order; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invoice_allocations_on_order ON public.invoice_allocations USING btree (po_number, part_number, order_type, po_line_number, ship_date);


--
-- Name: index_invoice_allocations_on_order_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invoice_allocations_on_order_key ON public.invoice_allocations USING btree (order_key);


--
-- Name: index_invoice_allocations_on_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invoice_allocations_on_order_row_id ON public.invoice_allocations USING btree (order_row_id);


--
-- Name: index_invoices_on_removed_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invoices_on_removed_by_id ON public.invoices USING btree (removed_by_id);


--
-- Name: index_invoices_on_uploaded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_invoices_on_uploaded_by_id ON public.invoices USING btree (uploaded_by_id);


--
-- Name: index_invoices_one_active_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_invoices_one_active_number ON public.invoices USING btree (kind, invoice_number) WHERE (removed_at IS NULL);


--
-- Name: index_manual_orders_on_business; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_manual_orders_on_business ON public.manual_orders USING btree (business);


--
-- Name: index_manual_orders_on_created_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_manual_orders_on_created_by_id ON public.manual_orders USING btree (created_by_id);


--
-- Name: index_manual_orders_on_group_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_manual_orders_on_group_key ON public.manual_orders USING btree (group_key);


--
-- Name: index_manual_orders_on_updated_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_manual_orders_on_updated_by_id ON public.manual_orders USING btree (updated_by_id);


--
-- Name: index_moq_alerts_on_batch_and_group; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_moq_alerts_on_batch_and_group ON public.moq_alerts USING btree (upload_batch_id, group_key) WHERE (order_row_id IS NOT NULL);


--
-- Name: index_moq_alerts_on_batch_and_manual_order; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_moq_alerts_on_batch_and_manual_order ON public.moq_alerts USING btree (upload_batch_id, manual_order_id) WHERE ((upload_batch_id IS NOT NULL) AND (manual_order_id IS NOT NULL));


--
-- Name: index_moq_alerts_on_batch_and_new; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_moq_alerts_on_batch_and_new ON public.moq_alerts USING btree (upload_batch_id, new_alert);


--
-- Name: index_moq_alerts_on_manual_order_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_moq_alerts_on_manual_order_id ON public.moq_alerts USING btree (manual_order_id);


--
-- Name: index_moq_alerts_on_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_moq_alerts_on_order_row_id ON public.moq_alerts USING btree (order_row_id);


--
-- Name: index_moq_alerts_on_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_moq_alerts_on_product_id ON public.moq_alerts USING btree (product_id);


--
-- Name: index_notifications_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_notifications_on_status ON public.notifications USING btree (status);


--
-- Name: index_notifications_on_upload_batch_id_and_kind; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_notifications_on_upload_batch_id_and_kind ON public.notifications USING btree (upload_batch_id, kind);


--
-- Name: index_order_deliveries_on_manual_order_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_deliveries_on_manual_order_id ON public.order_deliveries USING btree (manual_order_id);


--
-- Name: index_order_deliveries_on_marked_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_deliveries_on_marked_by_id ON public.order_deliveries USING btree (marked_by_id);


--
-- Name: index_order_deliveries_on_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_deliveries_on_order_row_id ON public.order_deliveries USING btree (order_row_id);


--
-- Name: index_order_deliveries_on_removed_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_deliveries_on_removed_by_id ON public.order_deliveries USING btree (removed_by_id);


--
-- Name: index_order_deliveries_one_active; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_order_deliveries_one_active ON public.order_deliveries USING btree (order_key, kind) WHERE (removed_at IS NULL);


--
-- Name: index_order_firm_dates_on_order_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_order_firm_dates_on_order_key ON public.order_firm_dates USING btree (order_key);


--
-- Name: index_order_merges_on_added_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_merges_on_added_by_id ON public.order_merges USING btree (added_by_id);


--
-- Name: index_order_merges_on_anchor_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_merges_on_anchor_key ON public.order_merges USING btree (anchor_key);


--
-- Name: index_order_merges_on_group_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_merges_on_group_key ON public.order_merges USING btree (group_key);


--
-- Name: index_order_merges_on_member_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_order_merges_on_member_key ON public.order_merges USING btree (member_key);


--
-- Name: index_order_rows_on_batch_and_excel_row; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_order_rows_on_batch_and_excel_row ON public.order_rows USING btree (upload_batch_id, source_row_number);


--
-- Name: index_order_rows_on_batch_current_ship_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_rows_on_batch_current_ship_date ON public.order_rows USING btree (upload_batch_id, current, ship_date);


--
-- Name: index_order_rows_on_batch_group_ship_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_rows_on_batch_group_ship_date ON public.order_rows USING btree (upload_batch_id, group_key, ship_date);


--
-- Name: index_order_rows_on_batch_part_po; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_rows_on_batch_part_po ON public.order_rows USING btree (upload_batch_id, part_number, po_number);


--
-- Name: index_order_rows_on_batch_po_part; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_rows_on_batch_po_part ON public.order_rows USING btree (upload_batch_id, po_number, part_number);


--
-- Name: index_order_rows_on_order_and_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_order_rows_on_order_and_batch ON public.order_rows USING btree (group_key, po_line_number, ship_date, upload_batch_id);


--
-- Name: index_part_ai_insights_on_part_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_part_ai_insights_on_part_number ON public.part_ai_insights USING btree (part_number);


--
-- Name: index_price_changes_on_changed_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_price_changes_on_changed_by_id ON public.price_changes USING btree (changed_by_id);


--
-- Name: index_price_changes_on_product_id_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_price_changes_on_product_id_and_created_at ON public.price_changes USING btree (product_id, created_at);


--
-- Name: index_price_changes_on_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_price_changes_on_upload_batch_id ON public.price_changes USING btree (upload_batch_id);


--
-- Name: index_price_changes_on_vendor_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_price_changes_on_vendor_product_id ON public.price_changes USING btree (vendor_product_id);


--
-- Name: index_product_conflicts_on_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_product_conflicts_on_product_id ON public.product_conflicts USING btree (product_id);


--
-- Name: index_product_conflicts_on_resolved_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_product_conflicts_on_resolved_by_id ON public.product_conflicts USING btree (resolved_by_id);


--
-- Name: index_product_conflicts_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_product_conflicts_on_status ON public.product_conflicts USING btree (status);


--
-- Name: index_product_conflicts_on_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_product_conflicts_on_upload_batch_id ON public.product_conflicts USING btree (upload_batch_id);


--
-- Name: index_product_conflicts_one_open_per_value; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_product_conflicts_one_open_per_value ON public.product_conflicts USING btree (product_id, incoming_commodity_type) WHERE ((status)::text = 'open'::text);


--
-- Name: index_products_on_created_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_products_on_created_by_id ON public.products USING btree (created_by_id);


--
-- Name: index_products_on_first_seen_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_products_on_first_seen_upload_batch_id ON public.products USING btree (first_seen_upload_batch_id);


--
-- Name: index_products_on_part_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_products_on_part_number ON public.products USING btree (part_number);


--
-- Name: index_purchase_issues_on_fingerprint; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_purchase_issues_on_fingerprint ON public.purchase_issues USING btree (fingerprint);


--
-- Name: index_purchase_issues_on_resolved_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_purchase_issues_on_resolved_by_id ON public.purchase_issues USING btree (resolved_by_id);


--
-- Name: index_purchase_issues_on_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_purchase_issues_on_status ON public.purchase_issues USING btree (status);


--
-- Name: index_purchase_issues_on_vendor_po_import_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_purchase_issues_on_vendor_po_import_id ON public.purchase_issues USING btree (vendor_po_import_id);


--
-- Name: index_quantity_changes_on_batch_and_key; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_quantity_changes_on_batch_and_key ON public.quantity_changes USING btree (upload_batch_id, business_key_hash);


--
-- Name: index_quantity_changes_on_manual_order_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_quantity_changes_on_manual_order_id ON public.quantity_changes USING btree (manual_order_id);


--
-- Name: index_quantity_changes_on_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_quantity_changes_on_order_row_id ON public.quantity_changes USING btree (order_row_id);


--
-- Name: index_quantity_changes_on_order_snapshot_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_quantity_changes_on_order_snapshot_row_id ON public.quantity_changes USING btree (order_snapshot_row_id);


--
-- Name: index_quantity_changes_on_previous_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_quantity_changes_on_previous_order_row_id ON public.quantity_changes USING btree (previous_order_row_id);


--
-- Name: index_quantity_changes_on_previous_order_snapshot_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_quantity_changes_on_previous_order_snapshot_row_id ON public.quantity_changes USING btree (previous_order_snapshot_row_id);


--
-- Name: index_quantity_changes_on_previous_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_quantity_changes_on_previous_upload_batch_id ON public.quantity_changes USING btree (previous_upload_batch_id);


--
-- Name: index_rfq_categories_on_lower_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rfq_categories_on_lower_name ON public.rfq_categories USING btree (lower((name)::text));


--
-- Name: index_rfq_commodities_on_letter; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rfq_commodities_on_letter ON public.rfq_commodities USING btree (letter);


--
-- Name: index_rfq_drawing_standards_on_rfq_drawing_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_drawing_standards_on_rfq_drawing_id ON public.rfq_drawing_standards USING btree (rfq_drawing_id);


--
-- Name: index_rfq_drawing_standards_on_rfq_standard_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_drawing_standards_on_rfq_standard_id ON public.rfq_drawing_standards USING btree (rfq_standard_id);


--
-- Name: index_rfq_drawings_on_rfq_line_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_drawings_on_rfq_line_id ON public.rfq_drawings USING btree (rfq_line_id);


--
-- Name: index_rfq_drawings_on_rfq_line_id_and_filename; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rfq_drawings_on_rfq_line_id_and_filename ON public.rfq_drawings USING btree (rfq_line_id, filename);


--
-- Name: index_rfq_drawings_on_sanitised_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_drawings_on_sanitised_by_id ON public.rfq_drawings USING btree (sanitised_by_id);


--
-- Name: index_rfq_dumps_on_entity_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_dumps_on_entity_and_created_at ON public.rfq_dumps USING btree (entity, created_at);


--
-- Name: index_rfq_dumps_on_uploaded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_dumps_on_uploaded_by_id ON public.rfq_dumps USING btree (uploaded_by_id);


--
-- Name: index_rfq_lines_on_comment_requested_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_comment_requested_by_id ON public.rfq_lines USING btree (comment_requested_by_id);


--
-- Name: index_rfq_lines_on_comment_status; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_comment_status ON public.rfq_lines USING btree (comment_status);


--
-- Name: index_rfq_lines_on_decision_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_decision_by_id ON public.rfq_lines USING btree (decision_by_id);


--
-- Name: index_rfq_lines_on_internal_comment_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_internal_comment_by_id ON public.rfq_lines USING btree (internal_comment_by_id);


--
-- Name: index_rfq_lines_on_price_entered_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_price_entered_by_id ON public.rfq_lines USING btree (price_entered_by_id);


--
-- Name: index_rfq_lines_on_quoted_vendor_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_quoted_vendor_id ON public.rfq_lines USING btree (quoted_vendor_id);


--
-- Name: index_rfq_lines_on_rfq_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_rfq_id ON public.rfq_lines USING btree (rfq_id);


--
-- Name: index_rfq_lines_on_rfq_id_and_quote_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rfq_lines_on_rfq_id_and_quote_number ON public.rfq_lines USING btree (rfq_id, quote_number);


--
-- Name: index_rfq_lines_on_sash_entered_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_sash_entered_by_id ON public.rfq_lines USING btree (sash_entered_by_id);


--
-- Name: index_rfq_lines_on_sash_pn; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_sash_pn ON public.rfq_lines USING btree (sash_pn);


--
-- Name: index_rfq_lines_on_supplier_price_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_supplier_price_by_id ON public.rfq_lines USING btree (supplier_price_by_id);


--
-- Name: index_rfq_lines_on_weight_entered_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_lines_on_weight_entered_by_id ON public.rfq_lines USING btree (weight_entered_by_id);


--
-- Name: index_rfq_standards_on_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rfq_standards_on_code ON public.rfq_standards USING btree (code);


--
-- Name: index_rfq_supplier_sends_on_batch; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_supplier_sends_on_batch ON public.rfq_supplier_sends USING btree (batch);


--
-- Name: index_rfq_supplier_sends_on_rfq_line_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_supplier_sends_on_rfq_line_id ON public.rfq_supplier_sends USING btree (rfq_line_id);


--
-- Name: index_rfq_supplier_sends_on_sent_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_supplier_sends_on_sent_by_id ON public.rfq_supplier_sends USING btree (sent_by_id);


--
-- Name: index_rfq_supplier_sends_on_vendor_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_supplier_sends_on_vendor_id ON public.rfq_supplier_sends USING btree (vendor_id);


--
-- Name: index_rfq_supplier_sends_on_vendor_id_and_sent_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfq_supplier_sends_on_vendor_id_and_sent_at ON public.rfq_supplier_sends USING btree (vendor_id, sent_at);


--
-- Name: index_rfqs_on_archived_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfqs_on_archived_at ON public.rfqs USING btree (archived_at);


--
-- Name: index_rfqs_on_due_changed_in_dump_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfqs_on_due_changed_in_dump_id ON public.rfqs USING btree (due_changed_in_dump_id);


--
-- Name: index_rfqs_on_entity_and_rfq_number; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_rfqs_on_entity_and_rfq_number ON public.rfqs USING btree (entity, rfq_number);


--
-- Name: index_rfqs_on_last_dump_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfqs_on_last_dump_id ON public.rfqs USING btree (last_dump_id);


--
-- Name: index_rfqs_on_new_in_dump_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfqs_on_new_in_dump_id ON public.rfqs USING btree (new_in_dump_id);


--
-- Name: index_rfqs_on_open_and_due_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfqs_on_open_and_due_date ON public.rfqs USING btree (open, due_date);


--
-- Name: index_rfqs_on_quote_submitted_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfqs_on_quote_submitted_by_id ON public.rfqs USING btree (quote_submitted_by_id);


--
-- Name: index_rfqs_on_quote_submitted_changed_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_rfqs_on_quote_submitted_changed_by_id ON public.rfqs USING btree (quote_submitted_changed_by_id);


--
-- Name: index_snapshot_rows_on_batch_and_part; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_snapshot_rows_on_batch_and_part ON public.order_snapshot_rows USING btree (upload_batch_id, part_number);


--
-- Name: index_snapshot_rows_on_batch_and_po; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_snapshot_rows_on_batch_and_po ON public.order_snapshot_rows USING btree (upload_batch_id, po_number, po_line_number);


--
-- Name: index_snapshot_rows_on_batch_and_ship_date; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_snapshot_rows_on_batch_and_ship_date ON public.order_snapshot_rows USING btree (upload_batch_id, ship_date);


--
-- Name: index_upload_batches_on_business_and_version; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_upload_batches_on_business_and_version ON public.upload_batches USING btree (business, version_number);


--
-- Name: index_upload_batches_on_completed_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_upload_batches_on_completed_at ON public.upload_batches USING btree (completed_at);


--
-- Name: index_upload_batches_on_failed_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_upload_batches_on_failed_at ON public.upload_batches USING btree (failed_at);


--
-- Name: index_upload_batches_on_file_sha256; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_upload_batches_on_file_sha256 ON public.upload_batches USING btree (file_sha256);


--
-- Name: index_upload_batches_on_previous_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_upload_batches_on_previous_upload_batch_id ON public.upload_batches USING btree (previous_upload_batch_id);


--
-- Name: index_upload_batches_on_status_and_created_at; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_upload_batches_on_status_and_created_at ON public.upload_batches USING btree (status, created_at);


--
-- Name: index_upload_batches_on_uploaded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_upload_batches_on_uploaded_by_id ON public.upload_batches USING btree (uploaded_by_id);


--
-- Name: index_users_on_created_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_users_on_created_by_id ON public.users USING btree (created_by_id);


--
-- Name: index_users_on_lower_email; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_users_on_lower_email ON public.users USING btree (lower((email)::text));


--
-- Name: index_vendor_order_placements_on_manual_order_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_placements_on_manual_order_id ON public.vendor_order_placements USING btree (manual_order_id);


--
-- Name: index_vendor_order_placements_on_order_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_placements_on_order_key ON public.vendor_order_placements USING btree (order_key);


--
-- Name: index_vendor_order_placements_on_order_row_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_placements_on_order_row_id ON public.vendor_order_placements USING btree (order_row_id);


--
-- Name: index_vendor_order_placements_on_placed_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_placements_on_placed_by_id ON public.vendor_order_placements USING btree (placed_by_id);


--
-- Name: index_vendor_order_placements_on_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_placements_on_product_id ON public.vendor_order_placements USING btree (product_id);


--
-- Name: index_vendor_order_placements_on_upload_batch_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_placements_on_upload_batch_id ON public.vendor_order_placements USING btree (upload_batch_id);


--
-- Name: index_vendor_order_placements_on_vendor_po_import_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_placements_on_vendor_po_import_id ON public.vendor_order_placements USING btree (vendor_po_import_id);


--
-- Name: index_vendor_order_receipts_on_created_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_receipts_on_created_by_id ON public.vendor_order_receipts USING btree (created_by_id);


--
-- Name: index_vendor_order_receipts_on_vendor_order_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_receipts_on_vendor_order_id ON public.vendor_order_receipts USING btree (vendor_order_id);


--
-- Name: index_vendor_order_receipts_on_vendor_po_import_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_order_receipts_on_vendor_po_import_id ON public.vendor_order_receipts USING btree (vendor_po_import_id);


--
-- Name: index_vendor_orders_on_goods_received_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_orders_on_goods_received_by_id ON public.vendor_orders USING btree (goods_received_by_id);


--
-- Name: index_vendor_orders_on_number; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_orders_on_number ON public.vendor_orders USING btree (number);


--
-- Name: index_vendor_orders_on_number_app; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_vendor_orders_on_number_app ON public.vendor_orders USING btree (number) WHERE ((source)::text = 'app'::text);


--
-- Name: index_vendor_orders_on_order_placed_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_orders_on_order_placed_by_id ON public.vendor_orders USING btree (order_placed_by_id);


--
-- Name: index_vendor_orders_on_source_order_key; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_orders_on_source_order_key ON public.vendor_orders USING btree (source_order_key);


--
-- Name: index_vendor_orders_on_vendor_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_orders_on_vendor_id ON public.vendor_orders USING btree (vendor_id);


--
-- Name: index_vendor_orders_on_vendor_order_placement_id_and_vendor_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_vendor_orders_on_vendor_order_placement_id_and_vendor_id ON public.vendor_orders USING btree (vendor_order_placement_id, vendor_id);


--
-- Name: index_vendor_po_imports_on_uploaded_by_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_po_imports_on_uploaded_by_id ON public.vendor_po_imports USING btree (uploaded_by_id);


--
-- Name: index_vendor_products_on_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendor_products_on_product_id ON public.vendor_products USING btree (product_id);


--
-- Name: index_vendor_products_on_vendor_id_and_product_id; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_vendor_products_on_vendor_id_and_product_id ON public.vendor_products USING btree (vendor_id, product_id);


--
-- Name: index_vendors_on_commodity_tags; Type: INDEX; Schema: public; Owner: -
--

CREATE INDEX index_vendors_on_commodity_tags ON public.vendors USING gin (commodity_tags);


--
-- Name: index_vendors_on_lower_code; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_vendors_on_lower_code ON public.vendors USING btree (lower((code)::text));


--
-- Name: index_vendors_on_lower_name; Type: INDEX; Schema: public; Owner: -
--

CREATE UNIQUE INDEX index_vendors_on_lower_name ON public.vendors USING btree (lower((name)::text));


--
-- Name: address_changes address_changes_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER address_changes_append_only BEFORE DELETE OR UPDATE ON public.address_changes FOR EACH ROW EXECUTE FUNCTION public.reject_history_mutation();


--
-- Name: audit_logs audit_logs_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER audit_logs_append_only BEFORE DELETE OR UPDATE ON public.audit_logs FOR EACH ROW EXECUTE FUNCTION public.reject_history_mutation();


--
-- Name: moq_alerts moq_alerts_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER moq_alerts_append_only BEFORE DELETE OR UPDATE ON public.moq_alerts FOR EACH ROW EXECUTE FUNCTION public.reject_history_mutation();


--
-- Name: order_rows order_rows_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER order_rows_append_only BEFORE DELETE OR UPDATE ON public.order_rows FOR EACH ROW EXECUTE FUNCTION public.reject_history_mutation();


--
-- Name: order_snapshot_rows order_snapshot_rows_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER order_snapshot_rows_append_only BEFORE DELETE OR UPDATE ON public.order_snapshot_rows FOR EACH ROW EXECUTE FUNCTION public.protect_snapshot_rows();


--
-- Name: quantity_changes quantity_changes_append_only; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER quantity_changes_append_only BEFORE DELETE OR UPDATE ON public.quantity_changes FOR EACH ROW EXECUTE FUNCTION public.reject_history_mutation();


--
-- Name: upload_batches upload_batches_protect_finished; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER upload_batches_protect_finished BEFORE DELETE OR UPDATE ON public.upload_batches FOR EACH ROW EXECUTE FUNCTION public.protect_finished_upload_batches();


--
-- Name: vendor_order_placements vendor_order_placements_locked; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER vendor_order_placements_locked BEFORE DELETE OR UPDATE ON public.vendor_order_placements FOR EACH ROW EXECUTE FUNCTION public.reject_placement_change();


--
-- Name: vendor_orders vendor_orders_locked; Type: TRIGGER; Schema: public; Owner: -
--

CREATE TRIGGER vendor_orders_locked BEFORE DELETE OR UPDATE ON public.vendor_orders FOR EACH ROW EXECUTE FUNCTION public.reject_vendor_order_change();


--
-- Name: address_changes fk_rails_02702585ce; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.address_changes
    ADD CONSTRAINT fk_rails_02702585ce FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: order_deliveries fk_rails_076b5c56c4; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_deliveries
    ADD CONSTRAINT fk_rails_076b5c56c4 FOREIGN KEY (marked_by_id) REFERENCES public.users(id);


--
-- Name: rfq_drawings fk_rails_0771f7f215; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawings
    ADD CONSTRAINT fk_rails_0771f7f215 FOREIGN KEY (rfq_line_id) REFERENCES public.rfq_lines(id);


--
-- Name: vendor_orders fk_rails_07cb380306; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_orders
    ADD CONSTRAINT fk_rails_07cb380306 FOREIGN KEY (vendor_order_placement_id) REFERENCES public.vendor_order_placements(id);


--
-- Name: invoices fk_rails_0d69083a54; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices
    ADD CONSTRAINT fk_rails_0d69083a54 FOREIGN KEY (removed_by_id) REFERENCES public.users(id);


--
-- Name: ageing_notifications fk_rails_0e43f85aef; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_notifications
    ADD CONSTRAINT fk_rails_0e43f85aef FOREIGN KEY (ageing_digest_id) REFERENCES public.ageing_digests(id);


--
-- Name: price_changes fk_rails_1051db0858; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_changes
    ADD CONSTRAINT fk_rails_1051db0858 FOREIGN KEY (vendor_product_id) REFERENCES public.vendor_products(id) ON DELETE SET NULL;


--
-- Name: vendor_orders fk_rails_149f2cf90d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_orders
    ADD CONSTRAINT fk_rails_149f2cf90d FOREIGN KEY (goods_received_by_id) REFERENCES public.users(id);


--
-- Name: rfqs fk_rails_1539f34afb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfqs
    ADD CONSTRAINT fk_rails_1539f34afb FOREIGN KEY (quote_submitted_by_id) REFERENCES public.users(id);


--
-- Name: price_changes fk_rails_16c0a4d23e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_changes
    ADD CONSTRAINT fk_rails_16c0a4d23e FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: rfqs fk_rails_1adc229208; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfqs
    ADD CONSTRAINT fk_rails_1adc229208 FOREIGN KEY (new_in_dump_id) REFERENCES public.rfq_dumps(id);


--
-- Name: moq_alerts fk_rails_1b49354c35; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.moq_alerts
    ADD CONSTRAINT fk_rails_1b49354c35 FOREIGN KEY (manual_order_id) REFERENCES public.manual_orders(id);


--
-- Name: purchase_issues fk_rails_1ce4db0c09; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.purchase_issues
    ADD CONSTRAINT fk_rails_1ce4db0c09 FOREIGN KEY (resolved_by_id) REFERENCES public.users(id);


--
-- Name: audit_logs fk_rails_1f26bc34ae; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.audit_logs
    ADD CONSTRAINT fk_rails_1f26bc34ae FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: product_conflicts fk_rails_1f3c3cb0b7; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_conflicts
    ADD CONSTRAINT fk_rails_1f3c3cb0b7 FOREIGN KEY (resolved_by_id) REFERENCES public.users(id);


--
-- Name: rfq_lines fk_rails_22337f44f1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_22337f44f1 FOREIGN KEY (weight_entered_by_id) REFERENCES public.users(id);


--
-- Name: vendor_order_placements fk_rails_23e3d928f2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements
    ADD CONSTRAINT fk_rails_23e3d928f2 FOREIGN KEY (manual_order_id) REFERENCES public.manual_orders(id);


--
-- Name: price_changes fk_rails_2d0ae995bb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_changes
    ADD CONSTRAINT fk_rails_2d0ae995bb FOREIGN KEY (product_id) REFERENCES public.products(id);


--
-- Name: ageing_notifications fk_rails_2dda75e39b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_notifications
    ADD CONSTRAINT fk_rails_2dda75e39b FOREIGN KEY (order_snapshot_row_id) REFERENCES public.order_snapshot_rows(id);


--
-- Name: vendor_order_placements fk_rails_2e04a01d7a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements
    ADD CONSTRAINT fk_rails_2e04a01d7a FOREIGN KEY (placed_by_id) REFERENCES public.users(id);


--
-- Name: vendor_order_placements fk_rails_2e35dcb211; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements
    ADD CONSTRAINT fk_rails_2e35dcb211 FOREIGN KEY (vendor_po_import_id) REFERENCES public.vendor_po_imports(id);


--
-- Name: purchase_issues fk_rails_2f33dd0380; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.purchase_issues
    ADD CONSTRAINT fk_rails_2f33dd0380 FOREIGN KEY (vendor_po_import_id) REFERENCES public.vendor_po_imports(id);


--
-- Name: rfq_lines fk_rails_335604c468; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_335604c468 FOREIGN KEY (price_entered_by_id) REFERENCES public.users(id);


--
-- Name: rfq_dumps fk_rails_33ffa59e23; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_dumps
    ADD CONSTRAINT fk_rails_33ffa59e23 FOREIGN KEY (uploaded_by_id) REFERENCES public.users(id);


--
-- Name: ageing_digests fk_rails_351ea1f8a1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_digests
    ADD CONSTRAINT fk_rails_351ea1f8a1 FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: rfqs fk_rails_363c252d92; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfqs
    ADD CONSTRAINT fk_rails_363c252d92 FOREIGN KEY (due_changed_in_dump_id) REFERENCES public.rfq_dumps(id);


--
-- Name: vendor_orders fk_rails_39c0467bd1; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_orders
    ADD CONSTRAINT fk_rails_39c0467bd1 FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);


--
-- Name: rfq_drawings fk_rails_3a00070a00; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawings
    ADD CONSTRAINT fk_rails_3a00070a00 FOREIGN KEY (sanitised_by_id) REFERENCES public.users(id);


--
-- Name: order_deliveries fk_rails_3af6b051b4; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_deliveries
    ADD CONSTRAINT fk_rails_3af6b051b4 FOREIGN KEY (removed_by_id) REFERENCES public.users(id);


--
-- Name: invoices fk_rails_414dbd7f0b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoices
    ADD CONSTRAINT fk_rails_414dbd7f0b FOREIGN KEY (uploaded_by_id) REFERENCES public.users(id);


--
-- Name: vendor_products fk_rails_443e06182c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_products
    ADD CONSTRAINT fk_rails_443e06182c FOREIGN KEY (product_id) REFERENCES public.products(id);


--
-- Name: users fk_rails_45307c95a3; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.users
    ADD CONSTRAINT fk_rails_45307c95a3 FOREIGN KEY (created_by_id) REFERENCES public.users(id);


--
-- Name: product_conflicts fk_rails_45ae6305cd; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_conflicts
    ADD CONSTRAINT fk_rails_45ae6305cd FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: notifications fk_rails_4777f8bf05; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.notifications
    ADD CONSTRAINT fk_rails_4777f8bf05 FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: vendor_order_placements fk_rails_48fbd30311; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements
    ADD CONSTRAINT fk_rails_48fbd30311 FOREIGN KEY (order_row_id) REFERENCES public.order_rows(id);


--
-- Name: quantity_changes fk_rails_499d631071; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT fk_rails_499d631071 FOREIGN KEY (previous_upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: ai_messages fk_rails_4a646eee8b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_messages
    ADD CONSTRAINT fk_rails_4a646eee8b FOREIGN KEY (ai_conversation_id) REFERENCES public.ai_conversations(id);


--
-- Name: rfq_lines fk_rails_4bb67266b8; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_4bb67266b8 FOREIGN KEY (decision_by_id) REFERENCES public.users(id);


--
-- Name: ageing_notifications fk_rails_53aeabf9c2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_notifications
    ADD CONSTRAINT fk_rails_53aeabf9c2 FOREIGN KEY (order_row_id) REFERENCES public.order_rows(id);


--
-- Name: rfq_lines fk_rails_56bcfcbcdf; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_56bcfcbcdf FOREIGN KEY (sash_entered_by_id) REFERENCES public.users(id);


--
-- Name: moq_alerts fk_rails_5735834603; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.moq_alerts
    ADD CONSTRAINT fk_rails_5735834603 FOREIGN KEY (order_row_id) REFERENCES public.order_rows(id);


--
-- Name: rfq_lines fk_rails_5ec9b3d84a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_5ec9b3d84a FOREIGN KEY (quoted_vendor_id) REFERENCES public.vendors(id) ON DELETE SET NULL;


--
-- Name: import_issues fk_rails_63570e8d7d; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_issues
    ADD CONSTRAINT fk_rails_63570e8d7d FOREIGN KEY (imported_by_id) REFERENCES public.users(id);


--
-- Name: vendor_order_receipts fk_rails_66509a4364; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_receipts
    ADD CONSTRAINT fk_rails_66509a4364 FOREIGN KEY (vendor_po_import_id) REFERENCES public.vendor_po_imports(id);


--
-- Name: rfq_drawing_standards fk_rails_665f2b32e6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawing_standards
    ADD CONSTRAINT fk_rails_665f2b32e6 FOREIGN KEY (rfq_drawing_id) REFERENCES public.rfq_drawings(id);


--
-- Name: import_issues fk_rails_66b84faf19; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_issues
    ADD CONSTRAINT fk_rails_66b84faf19 FOREIGN KEY (resolved_by_id) REFERENCES public.users(id);


--
-- Name: rfq_supplier_sends fk_rails_6d985fddc3; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_supplier_sends
    ADD CONSTRAINT fk_rails_6d985fddc3 FOREIGN KEY (vendor_id) REFERENCES public.vendors(id);


--
-- Name: quantity_changes fk_rails_6db61947e6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT fk_rails_6db61947e6 FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: rfq_lines fk_rails_73b26ff66e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_73b26ff66e FOREIGN KEY (supplier_price_by_id) REFERENCES public.users(id);


--
-- Name: vendor_order_receipts fk_rails_7575b9c029; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_receipts
    ADD CONSTRAINT fk_rails_7575b9c029 FOREIGN KEY (created_by_id) REFERENCES public.users(id);


--
-- Name: rfq_lines fk_rails_791038dc03; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_791038dc03 FOREIGN KEY (rfq_id) REFERENCES public.rfqs(id);


--
-- Name: order_deliveries fk_rails_7a7f674dbb; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_deliveries
    ADD CONSTRAINT fk_rails_7a7f674dbb FOREIGN KEY (order_row_id) REFERENCES public.order_rows(id);


--
-- Name: rfq_lines fk_rails_7c7d0ca4c2; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_7c7d0ca4c2 FOREIGN KEY (internal_comment_by_id) REFERENCES public.users(id);


--
-- Name: rfqs fk_rails_7ee7823ac6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfqs
    ADD CONSTRAINT fk_rails_7ee7823ac6 FOREIGN KEY (last_dump_id) REFERENCES public.rfq_dumps(id);


--
-- Name: manual_orders fk_rails_7f5d78ffa7; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manual_orders
    ADD CONSTRAINT fk_rails_7f5d78ffa7 FOREIGN KEY (updated_by_id) REFERENCES public.users(id);


--
-- Name: rfq_supplier_sends fk_rails_85b3a68c78; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_supplier_sends
    ADD CONSTRAINT fk_rails_85b3a68c78 FOREIGN KEY (sent_by_id) REFERENCES public.users(id) ON DELETE SET NULL;


--
-- Name: rfq_drawing_standards fk_rails_8823d4c4d6; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_drawing_standards
    ADD CONSTRAINT fk_rails_8823d4c4d6 FOREIGN KEY (rfq_standard_id) REFERENCES public.rfq_standards(id);


--
-- Name: vendor_order_placements fk_rails_8fa39ea913; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements
    ADD CONSTRAINT fk_rails_8fa39ea913 FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: rfq_lines fk_rails_8fa4954c35; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_lines
    ADD CONSTRAINT fk_rails_8fa4954c35 FOREIGN KEY (comment_requested_by_id) REFERENCES public.users(id);


--
-- Name: quantity_changes fk_rails_90ce969403; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT fk_rails_90ce969403 FOREIGN KEY (order_row_id) REFERENCES public.order_rows(id);


--
-- Name: active_storage_variant_records fk_rails_993965df05; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_variant_records
    ADD CONSTRAINT fk_rails_993965df05 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: import_issues fk_rails_a0cf0ea4e7; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_issues
    ADD CONSTRAINT fk_rails_a0cf0ea4e7 FOREIGN KEY (product_id) REFERENCES public.products(id) ON DELETE SET NULL;


--
-- Name: invoice_allocations fk_rails_a7336e4783; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoice_allocations
    ADD CONSTRAINT fk_rails_a7336e4783 FOREIGN KEY (manual_order_id) REFERENCES public.manual_orders(id);


--
-- Name: ageing_digests fk_rails_a8bc51aaf0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ageing_digests
    ADD CONSTRAINT fk_rails_a8bc51aaf0 FOREIGN KEY (requested_by_id) REFERENCES public.users(id);


--
-- Name: rfq_supplier_sends fk_rails_ac4ba01cad; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfq_supplier_sends
    ADD CONSTRAINT fk_rails_ac4ba01cad FOREIGN KEY (rfq_line_id) REFERENCES public.rfq_lines(id) ON DELETE CASCADE;


--
-- Name: products fk_rails_aefb4f3a33; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT fk_rails_aefb4f3a33 FOREIGN KEY (created_by_id) REFERENCES public.users(id);


--
-- Name: price_changes fk_rails_b3d5483fde; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.price_changes
    ADD CONSTRAINT fk_rails_b3d5483fde FOREIGN KEY (changed_by_id) REFERENCES public.users(id);


--
-- Name: moq_alerts fk_rails_b49d84f22c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.moq_alerts
    ADD CONSTRAINT fk_rails_b49d84f22c FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: order_snapshot_rows fk_rails_b4e1f58c36; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_snapshot_rows
    ADD CONSTRAINT fk_rails_b4e1f58c36 FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: address_changes fk_rails_b54e3c444a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.address_changes
    ADD CONSTRAINT fk_rails_b54e3c444a FOREIGN KEY (manual_order_id) REFERENCES public.manual_orders(id);


--
-- Name: address_changes fk_rails_b7aaec717a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.address_changes
    ADD CONSTRAINT fk_rails_b7aaec717a FOREIGN KEY (previous_upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: quantity_changes fk_rails_bb0c15f79e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT fk_rails_bb0c15f79e FOREIGN KEY (previous_order_row_id) REFERENCES public.order_rows(id);


--
-- Name: invoice_allocations fk_rails_be787a4a29; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoice_allocations
    ADD CONSTRAINT fk_rails_be787a4a29 FOREIGN KEY (invoice_id) REFERENCES public.invoices(id);


--
-- Name: upload_batches fk_rails_c39769a808; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.upload_batches
    ADD CONSTRAINT fk_rails_c39769a808 FOREIGN KEY (uploaded_by_id) REFERENCES public.users(id);


--
-- Name: active_storage_attachments fk_rails_c3b3935057; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.active_storage_attachments
    ADD CONSTRAINT fk_rails_c3b3935057 FOREIGN KEY (blob_id) REFERENCES public.active_storage_blobs(id);


--
-- Name: vendor_order_receipts fk_rails_c444c1a33c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_receipts
    ADD CONSTRAINT fk_rails_c444c1a33c FOREIGN KEY (vendor_order_id) REFERENCES public.vendor_orders(id);


--
-- Name: vendor_order_placements fk_rails_c8e917d54e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_order_placements
    ADD CONSTRAINT fk_rails_c8e917d54e FOREIGN KEY (product_id) REFERENCES public.products(id);


--
-- Name: quantity_changes fk_rails_cccd32cc67; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT fk_rails_cccd32cc67 FOREIGN KEY (manual_order_id) REFERENCES public.manual_orders(id);


--
-- Name: invoice_allocations fk_rails_ccf5baac61; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.invoice_allocations
    ADD CONSTRAINT fk_rails_ccf5baac61 FOREIGN KEY (order_row_id) REFERENCES public.order_rows(id);


--
-- Name: manual_orders fk_rails_d15731e330; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.manual_orders
    ADD CONSTRAINT fk_rails_d15731e330 FOREIGN KEY (created_by_id) REFERENCES public.users(id);


--
-- Name: moq_alerts fk_rails_d1ebb4b42e; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.moq_alerts
    ADD CONSTRAINT fk_rails_d1ebb4b42e FOREIGN KEY (product_id) REFERENCES public.products(id);


--
-- Name: import_issues fk_rails_d3bb7326ca; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.import_issues
    ADD CONSTRAINT fk_rails_d3bb7326ca FOREIGN KEY (vendor_product_id) REFERENCES public.vendor_products(id) ON DELETE SET NULL;


--
-- Name: quantity_changes fk_rails_dba99be903; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT fk_rails_dba99be903 FOREIGN KEY (order_snapshot_row_id) REFERENCES public.order_snapshot_rows(id);


--
-- Name: vendor_po_imports fk_rails_dbda815168; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_po_imports
    ADD CONSTRAINT fk_rails_dbda815168 FOREIGN KEY (uploaded_by_id) REFERENCES public.users(id);


--
-- Name: vendor_products fk_rails_dc716d7803; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_products
    ADD CONSTRAINT fk_rails_dc716d7803 FOREIGN KEY (vendor_id) REFERENCES public.vendors(id) ON DELETE CASCADE;


--
-- Name: order_rows fk_rails_dde6d74b6b; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_rows
    ADD CONSTRAINT fk_rails_dde6d74b6b FOREIGN KEY (upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: order_deliveries fk_rails_eb5d2fbcc0; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_deliveries
    ADD CONSTRAINT fk_rails_eb5d2fbcc0 FOREIGN KEY (manual_order_id) REFERENCES public.manual_orders(id);


--
-- Name: order_merges fk_rails_f06959002c; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.order_merges
    ADD CONSTRAINT fk_rails_f06959002c FOREIGN KEY (added_by_id) REFERENCES public.users(id);


--
-- Name: app_settings fk_rails_f31be33b10; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.app_settings
    ADD CONSTRAINT fk_rails_f31be33b10 FOREIGN KEY (updated_by_id) REFERENCES public.users(id);


--
-- Name: vendor_orders fk_rails_f3b4e77c67; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.vendor_orders
    ADD CONSTRAINT fk_rails_f3b4e77c67 FOREIGN KEY (order_placed_by_id) REFERENCES public.users(id);


--
-- Name: product_conflicts fk_rails_f74a21bb34; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.product_conflicts
    ADD CONSTRAINT fk_rails_f74a21bb34 FOREIGN KEY (product_id) REFERENCES public.products(id);


--
-- Name: quantity_changes fk_rails_f76a2d5734; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.quantity_changes
    ADD CONSTRAINT fk_rails_f76a2d5734 FOREIGN KEY (previous_order_snapshot_row_id) REFERENCES public.order_snapshot_rows(id);


--
-- Name: products fk_rails_f774f6fc1a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.products
    ADD CONSTRAINT fk_rails_f774f6fc1a FOREIGN KEY (first_seen_upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: rfqs fk_rails_f7ebdb1fe9; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.rfqs
    ADD CONSTRAINT fk_rails_f7ebdb1fe9 FOREIGN KEY (quote_submitted_changed_by_id) REFERENCES public.users(id);


--
-- Name: ai_conversations fk_rails_faada8ac9a; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.ai_conversations
    ADD CONSTRAINT fk_rails_faada8ac9a FOREIGN KEY (user_id) REFERENCES public.users(id);


--
-- Name: help_videos fk_rails_fb1b505a49; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.help_videos
    ADD CONSTRAINT fk_rails_fb1b505a49 FOREIGN KEY (uploaded_by_id) REFERENCES public.users(id);


--
-- Name: address_changes fk_rails_fcc4488252; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.address_changes
    ADD CONSTRAINT fk_rails_fcc4488252 FOREIGN KEY (previous_order_row_id) REFERENCES public.order_rows(id);


--
-- Name: upload_batches fk_rails_fced93fee8; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.upload_batches
    ADD CONSTRAINT fk_rails_fced93fee8 FOREIGN KEY (previous_upload_batch_id) REFERENCES public.upload_batches(id);


--
-- Name: address_changes fk_rails_fdaf55e9ac; Type: FK CONSTRAINT; Schema: public; Owner: -
--

ALTER TABLE ONLY public.address_changes
    ADD CONSTRAINT fk_rails_fdaf55e9ac FOREIGN KEY (order_row_id) REFERENCES public.order_rows(id);


--
-- PostgreSQL database dump complete
--

SET search_path TO "$user", public;

INSERT INTO "schema_migrations" (version) VALUES
('20261228000004'),
('20261228000002'),
('20261228000001'),
('20261224000007'),
('20261224000004'),
('20261224000003'),
('20261224000002'),
('20261224000001'),
('20261223200002'),
('20261223200001'),
('20261223100001'),
('20261222500003'),
('20261222500002'),
('20261222500001'),
('20261222400001'),
('20261222300001'),
('20261222200002'),
('20261222200001'),
('20261222100004'),
('20261222100003'),
('20261222100002'),
('20261222100001'),
('20261209000001'),
('20261208000005'),
('20261208000004'),
('20261208000003'),
('20261208000002'),
('20261208000001'),
('20261207000003'),
('20261207000002'),
('20261207000001'),
('20261204000001'),
('20261203000003'),
('20261203000002'),
('20261203000001'),
('20261202000003'),
('20261202000002'),
('20261202000001'),
('20261130000001'),
('20261126000001'),
('20261123000002'),
('20261123000001'),
('20261120000001'),
('20261119000001'),
('20261114000007'),
('20261114000006'),
('20261114000005'),
('20261114000004'),
('20261114000003'),
('20261114000002'),
('20261114000001'),
('20261112000001'),
('20261106100001'),
('20261106000001'),
('20261105000002'),
('20261030000001'),
('20261029000001'),
('20261027000001'),
('20261023000001'),
('20261022000002'),
('20261022000001'),
('20261021000004'),
('20261021000003'),
('20261021000002'),
('20261020000002'),
('20261020000001'),
('20261019000002'),
('20261019000001'),
('20261016000002'),
('20261016000001'),
('20261015000003'),
('20261015000002'),
('20261015000001'),
('20261014120001'),
('20261014090001'),
('20261013130001'),
('20261013120001'),
('20261013090001'),
('20261012150001'),
('20261012120001'),
('20261012090001'),
('20261009160001'),
('20261009120001'),
('20261009090001'),
('20261007090001'),
('20261006090001'),
('20261005140001'),
('20261005120001'),
('20261005090001'),
('20261003090001'),
('20261001160001'),
('20261001140001'),
('20261001120001'),
('20261001090001'),
('20260930170001'),
('20260930150001'),
('20260930120001'),
('20260930090001'),
('20260929120001'),
('20260929100001'),
('20260929090009'),
('20260929090008'),
('20260929090007'),
('20260929090006'),
('20260929090005'),
('20260929090004'),
('20260929090003'),
('20260929090002'),
('20260929090001'),
('20260929085914');

