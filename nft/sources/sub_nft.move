module nft::sub_nft;

use nft::file_nft::{Self, FileNFT};
use std::string::{Self, String};
use sui::balance::{Self, Balance};
use sui::clock::{Self, Clock};
use sui::coin::{Self, Coin};
use sui::event;
use sui::object::{Self, UID, ID};
use sui::sui::SUI;
use sui::table::{Self, Table};
use sui::transfer;
use sui::tx_context::{Self, TxContext};
use sui::url::{Self, Url};
use sui::vec_set::{Self, VecSet};

// 구독권 등급
public struct SubTier has copy, drop, store {
    tier_id: u8,
    name: String,
    description: String,
    price: u64,
    max_subscribers: u64,
}

// 구독권 NFT (거래 가능)
public struct SubNFT has key, store {
    id: UID,
    owner: address,
    creator: address,
    tier: SubTier,
    start_at: u64, // 구독 시작
    expiry_at: u64, // 구독 만료
    is_active: bool, // 구독 만료 여부
    is_transferable: bool, // 거래 가능 여부
}

// 크리에이터 구독 관리자
public struct CreatorSubManager has key {
    id: UID,
    creator: address,
    tiers: Table<u8, SubTier>, // 크리에이터가 설정한 구독권 등급
    subscribers: Table<u8, VecSet<address>>, // 현재 구독자들 (등급별)
    nfts: Table<address, ID>, // 구독자별 NFT
}

// 구독권 구매 이벤트
public struct SubCreated has copy, drop {
    sub_id: ID,
    subscriber: address,
    creator: address,
    tier_id: u8,
    price: u64,
}

// 구독권 거래 이벤트
public struct SubTransffered has copy, drop {
    sub_id: ID,
    creator: address,
    from: address,
    to: address,
    tier_id: u8,
}

// 구독권 만료 이벤트
public struct SubExpired has copy, drop {
    sub_id: ID,
    subscriber: address,
    creator: address,
}

// --------------------------------------------

const E_INSUFFICIENT_PAYMENT: u64 = 0;
const E_SUBSCRIPTION_EXPIRED: u64 = 1;
const E_INVALID_TIER: u64 = 2;
const E_MAX_SUBSCRIBERS_REACHED: u64 = 3;
const E_ALREADY_SUBSCRIBED: u64 = 4;
const E_NOT_TRANSFERABLE: u64 = 5;
const E_NOT_CREATOR: u64 = 6;
const E_TIER_NOT_FOUND: u64 = 7;

// 크리에이터 메서드 --------------------------------------------

// 크리에이터 구독 관리자 생성
public fun create_sub_manager(creator: address, ctx: &mut TxContext) {
    let new_sub_manager = CreatorSubManager {
        id: object::new(ctx),
        creator,
        tiers: table::new(ctx),
        subscribers: table::new(ctx),
        nfts: table::new(ctx),
    };
    transfer::share_object(new_sub_manager);
}

// 새로운 등급 생성
public fun create_sub_tier(
    tier_id: u8,
    name: String,
    description: String,
    price: u64,
    max_subscribers: u64,
): SubTier {
    let new_tier = SubTier {
        tier_id,
        name,
        description,
        price,
        max_subscribers,
    };
    new_tier
}

// 관리자에 구독권 등급 추가
public fun add_sub_tier(manager: &mut CreatorSubManager, tier: SubTier, ctx: &mut TxContext) {
    let sender = tx_context::sender(ctx);
    assert!(sender == manager.creator, E_NOT_CREATOR);

    table::add(&mut manager.tiers, tier.tier_id, tier);
    table::add(&mut manager.subscribers, tier.tier_id, vec_set::empty());
}

// 구독자 메서드 --------------------------------------------

// 구독권 NFT 생성 (=구매)
public fun create_sub_nft(
    creator: address,
    tier_id: u8,
    is_transferable: bool, // 거래 가능 여부
    duration_days: u64, // 기간
    clock: &Clock,
    mut payment: Coin<SUI>,
    manager: &mut CreatorSubManager,
    ctx: &mut TxContext,
): SubNFT {
    let owner = tx_context::sender(ctx);

    // 등급 존재 확인
    assert!(table::contains(&manager.tiers, tier_id), E_TIER_NOT_FOUND);
    let tier = table::borrow(&manager.tiers, tier_id);

    // 지불 금액 확인
    let payment_amount = coin::value<SUI>(&payment);
    assert!(payment_amount >= tier.price, E_INSUFFICIENT_PAYMENT);

    // 이미 구독 중인지 확인
    assert!(!table::contains(&manager.nfts, owner), E_ALREADY_SUBSCRIBED);

    // 구독권 NFT 생성
    let current_time = clock::timestamp_ms(clock);
    let expiry_time = if (duration_days == 0) {
        0 // 무제한
    } else {
        current_time + (duration_days * 24 * 60 * 60 * 1000) // 밀리초로 변환
    };

    let new_sub_nft = SubNFT {
        id: object::new(ctx),
        owner,
        creator,
        tier: *tier,
        start_at: current_time,
        expiry_at: expiry_time,
        is_active: true,
        is_transferable,
    };

    // 관리자에 추가
    let subscribers = table::borrow_mut(&mut manager.subscribers, tier_id);
    vec_set::insert(subscribers, owner);
    table::add(&mut manager.nfts, owner, object::id(&new_sub_nft));

    // 이벤트
    event::emit(SubCreated {
        sub_id: object::id(&new_sub_nft),
        subscriber: owner,
        creator,
        tier_id: tier.tier_id,
        price: tier.price,
    });

    // 차액 계산
    if (payment_amount > tier.price) {
        let change = payment_amount - tier.price;
        let change_coin = coin::split(&mut payment, change, ctx);
        transfer::public_transfer(change_coin, owner);
        coin::destroy_zero(payment);
    } else {
        coin::destroy_zero(payment);
    };
    new_sub_nft
}

// 구매 후 구독자에게 전송
public fun transfer_to_sub(sub_nft: SubNFT, owner: address) {
    transfer::public_transfer(sub_nft, owner);
}

// 구독권 NFT 거래
public fun transfer_sub_nft(
    sub_nft: &mut SubNFT,
    manager: &mut CreatorSubManager,
    new_owner: address,
) {
    assert!(sub_nft.is_transferable, E_NOT_TRANSFERABLE);

    let old_owner = sub_nft.owner;
    let tier_id = sub_nft.tier.tier_id;

    // 기존 소유자를 목록에서 제거
    let subscribers = table::borrow_mut(&mut manager.subscribers, tier_id);
    vec_set::remove(subscribers, &old_owner);

    // 새로운 소유자를 목록에 추가
    vec_set::insert(subscribers, new_owner);

    // 소유자 변경
    sub_nft.owner = new_owner;

    // 이벤트
    event::emit(SubTransffered {
        sub_id: object::id(sub_nft),
        creator: sub_nft.creator,
        from: old_owner,
        to: new_owner,
        tier_id,
    })
}

// 구독권 유효 여부 확인
public fun is_sub_valid(sub_nft: &SubNFT, clock: &Clock): bool {
    if (!sub_nft.is_active) return false;
    if (sub_nft.expiry_at == 0) return true;
    clock::timestamp_ms(clock) <= sub_nft.expiry_at
}

// 구독권 만료 처리
public fun expire_sub(sub_nft: &mut SubNFT, manager: &mut CreatorSubManager, clock: &Clock) {
    // 만료일이 지났는지 확인
    if (sub_nft.expiry_at > 0 && clock::timestamp_ms(clock) > sub_nft.expiry_at) {
        sub_nft.is_active = false;
    };

    // 관리자에서 구독자 제거
    let tier_id = sub_nft.tier.tier_id;
    let subscribers = table::borrow_mut(&mut manager.subscribers, tier_id);
    vec_set::remove(subscribers, &sub_nft.owner);
    table::remove(&mut manager.nfts, sub_nft.owner);

    // 이벤트
    event::emit(SubExpired {
        sub_id: object::id(sub_nft),
        subscriber: sub_nft.owner,
        creator: sub_nft.creator,
    });
}

// 윤형, 준하 part--------------------------------------------

// 등급에 따른 파일 접근 권한 확인 (return bool)

// 구독권 정보 조회 (return SubNFT)

// 크리에이터 구독자 or 구독자수 조회 (return CreatorSubManager.nfts)
