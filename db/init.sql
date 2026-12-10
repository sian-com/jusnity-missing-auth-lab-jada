-- 学習用ラボのDB初期化スクリプト（ローカル専用の固定認証情報だけを使う。本番や社内システムへ流用しない）
-- すべて架空の見本データ（実在の人物・団体・取引先とは無関係）

-- アプリの接続ロール。表への権限は、末尾の GRANT で付ける3つの表の SELECT だけ（書き込み・表の作成はできない）。
-- PostgreSQL が PUBLIC に既定で与える権限のうち、このDBへの接続と pg_catalog などの参照は残る
CREATE ROLE lab_app WITH LOGIN PASSWORD 'lab_app_local_pass'
    NOSUPERUSER NOCREATEDB NOCREATEROLE NOREPLICATION NOBYPASSRLS;

-- 登録されている人の情報（12項目）
CREATE TABLE lab_members (
    id SERIAL PRIMARY KEY,
    full_name VARCHAR(64) NOT NULL,          -- 氏名
    kana_name VARCHAR(64) NOT NULL,          -- ふりがな
    birth_date DATE NOT NULL,                -- 生年月日
    postal_code VARCHAR(8) NOT NULL,         -- 郵便番号
    address TEXT NOT NULL,                   -- 住所
    shipping_address TEXT NOT NULL,          -- 送付先住所
    phone VARCHAR(20) NOT NULL,              -- 電話番号
    email VARCHAR(128) NOT NULL,             -- メールアドレス
    lab_cert_no VARCHAR(16),                 -- 資格の認定番号（持っている人だけ）
    route_note TEXT NOT NULL,                -- 最寄り駅・経路など精算に使う情報
    remarks TEXT NOT NULL,                   -- 備考
    role_type VARCHAR(16) NOT NULL           -- このアプリでの権限の種別
);

-- 登録されている取引先の情報（名称だけ）
CREATE TABLE lab_partners (
    id SERIAL PRIMARY KEY,
    partner_name VARCHAR(64) NOT NULL
);

-- ログイン用のアカウント（パスワードは PBKDF2-HMAC-SHA256 のハッシュで持つ）
CREATE TABLE lab_accounts (
    login_id VARCHAR(32) PRIMARY KEY,
    password_hash TEXT NOT NULL,
    member_id INTEGER NOT NULL REFERENCES lab_members (id)
);

INSERT INTO lab_members (
    full_name, kana_name, birth_date, postal_code, address, shipping_address,
    phone, email, lab_cert_no, route_note, remarks, role_type
) VALUES
('山田 太郎', 'やまだ たろう', '1984-04-12', '000-0001', '東京都サンプル区1-1-1', '東京都サンプル区1-1-1', '090-0000-0001', 'taro.yamada@example.com', 'LAB-C-0001', 'サンプル中央駅からテスト台駅まで往復', '見本データ', 'admin'),
('佐藤 花子', 'さとう はなこ', '1990-08-23', '000-0002', '東京都サンプル区2-2-2', '東京都サンプル区2-2-2 見本ビル201', '090-0000-0002', 'hanako.sato@example.com', 'LAB-C-0002', 'サンプル東駅から見本町駅まで往復', '見本データ', 'approver'),
('鈴木 一郎', 'すずき いちろう', '1978-11-05', '000-0003', '東京都サンプル区3-3-3', '東京都サンプル区3-3-3', '090-0000-0003', 'ichiro.suzuki@example.com', NULL, 'サンプル西駅からテスト台駅まで片道', '見本データ', 'applicant'),
('高橋 美咲', 'たかはし みさき', '1995-02-19', '000-0004', '東京都サンプル区4-4-4', '東京都サンプル区4-4-4', '090-0000-0004', 'misaki.takahashi@example.com', 'LAB-C-0003', 'サンプル南駅から見本町駅まで往復', '見本データ', 'applicant'),
('田中 健太', 'たなか けんた', '1987-06-30', '000-0005', '東京都サンプル区5-5-5', '東京都サンプル区5-5-5 見本荘102', '090-0000-0005', 'kenta.tanaka@example.com', NULL, 'サンプル北駅からテスト台駅まで往復', '見本データ', 'applicant'),
('伊藤 裕子', 'いとう ゆうこ', '1982-09-14', '000-0006', '東京都サンプル区6-6-6', '東京都サンプル区6-6-6', '090-0000-0006', 'yuko.ito@example.com', 'LAB-C-0004', 'サンプル中央駅から見本町駅まで片道', '見本データ', 'applicant'),
('渡辺 誠', 'わたなべ まこと', '1975-12-01', '000-0007', '東京都サンプル区7-7-7', '東京都サンプル区7-7-7', '090-0000-0007', 'makoto.watanabe@example.com', NULL, 'サンプル東駅からテスト台駅まで往復', '見本データ', 'approver'),
('中村 彩', 'なかむら あや', '1992-03-27', '000-0008', '東京都サンプル区8-8-8', '東京都サンプル区8-8-8 見本ハイツ303', '090-0000-0008', 'aya.nakamura@example.com', 'LAB-C-0005', 'サンプル西駅から見本町駅まで往復', '見本データ', 'applicant'),
('小林 翔', 'こばやし しょう', '1989-07-08', '000-0009', '東京都サンプル区9-9-9', '東京都サンプル区9-9-9', '090-0000-0009', 'sho.kobayashi@example.com', NULL, 'サンプル南駅からテスト台駅まで片道', '見本データ', 'applicant'),
('加藤 直美', 'かとう なおみ', '1980-01-16', '000-0010', '東京都サンプル区10-10-10', '東京都サンプル区10-10-10', '090-0000-0010', 'naomi.kato@example.com', 'LAB-C-0006', 'サンプル北駅から見本町駅まで往復', '見本データ', 'applicant');

INSERT INTO lab_partners (partner_name) VALUES
('架空商事A株式会社'),
('架空印刷B株式会社'),
('架空旅行C株式会社'),
('架空運輸D株式会社'),
('架空文具E株式会社');

-- 見本アカウント（教材用の固定値）： login_id = demo_staff ／ password = lab-demo-pass-0001
INSERT INTO lab_accounts (login_id, password_hash, member_id) VALUES
('demo_staff', 'pbkdf2_sha256$600000$6c61622d64656d6f2d73616c742d3031$6e2471e9d052fdefced0d0dd9d363eca201fa9b2e7abf8f118efadf4f333d4c9', 1);

GRANT SELECT ON lab_members, lab_partners, lab_accounts TO lab_app;

-- 既定では PUBLIC に一時表の作成（TEMPORARY）が許されている。このアプリは使わないので外す
REVOKE TEMPORARY ON DATABASE lab_expense FROM PUBLIC;
