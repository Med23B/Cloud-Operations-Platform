--
-- PostgreSQL database dump
--

\restrict sV7eA4sZWUFhHH0NUT0kTN7Nyd94TcNMpewhMf6QM8Ow5dqRIHOH76N6n9jiFGw

-- Dumped from database version 16.16
-- Dumped by pg_dump version 16.16

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: items; Type: TABLE; Schema: public; Owner: demo
--

CREATE TABLE public.items (
    id integer NOT NULL,
    name text,
    display_name text
);


ALTER TABLE public.items OWNER TO demo;

--
-- Name: items_id_seq; Type: SEQUENCE; Schema: public; Owner: demo
--

CREATE SEQUENCE public.items_id_seq
    AS integer
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1;


ALTER SEQUENCE public.items_id_seq OWNER TO demo;

--
-- Name: items_id_seq; Type: SEQUENCE OWNED BY; Schema: public; Owner: demo
--

ALTER SEQUENCE public.items_id_seq OWNED BY public.items.id;


--
-- Name: items id; Type: DEFAULT; Schema: public; Owner: demo
--

ALTER TABLE ONLY public.items ALTER COLUMN id SET DEFAULT nextval('public.items_id_seq'::regclass);


--
-- Data for Name: items; Type: TABLE DATA; Schema: public; Owner: demo
--

COPY public.items (id, name, display_name) FROM stdin;
1	alpha	alpha
2	beta	beta
3	gamma	gamma
4	delta	delta
5	zeta	zeta
\.


--
-- Name: items_id_seq; Type: SEQUENCE SET; Schema: public; Owner: demo
--

SELECT pg_catalog.setval('public.items_id_seq', 5, true);


--
-- Name: items items_pkey; Type: CONSTRAINT; Schema: public; Owner: demo
--

ALTER TABLE ONLY public.items
    ADD CONSTRAINT items_pkey PRIMARY KEY (id);


--
-- PostgreSQL database dump complete
--

\unrestrict sV7eA4sZWUFhHH0NUT0kTN7Nyd94TcNMpewhMf6QM8Ow5dqRIHOH76N6n9jiFGw

