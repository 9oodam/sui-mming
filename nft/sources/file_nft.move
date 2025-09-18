module nft::file_nft;

use std::string::{String, utf8};
use std::vector;
use sui::clock::{Self, Clock};
use sui::coin::{Coin, value};
use sui::event;
use sui::object::{UID, ID, new, id};
use sui::sui::SUI;
use sui::table::{Self, Table};
use sui::transfer;
use sui::tx_context::{TxContext, sender};
use sui::vec_set::{Self, VecSet};

// Walrus 에 업로드된 파일 매핑 정보
public struct FileNFT has key, store {
    id: UID,
    owner: address, // 크리에이터 주소
    walrus_blob_id: String,
    file_name: String,
    description: String,
    file_size: u64, // 파일 크기
    file_type: u8, // 파일 타입 (0 = file, 1 = video)
    release_at: u64, // 공개 시간
    created_at: u64, // 생성 시간
    is_deleted: bool, // 삭제 여부
}

// 크리에이터별 파일 관리
public struct CreatorFileManager has key {
    id: UID,
    creator: address,
    files: VecSet<ID>,
}

// 이벤트
public struct FileNFTCreated has copy, drop {
    file_nft_id: ID,
    owner: address,
    walrus_blob_id: String,
    file_name: String,
    release_at: u64,
}

// --------------------------------------------

const E_NOT_CREATOR: u64 = 0;
const E_ALREADY_DELETED: u64 = 1;

// --------------------------------------------

// 파일 관리자 생성
public fun create_file_manager(creator: address, ctx: &mut TxContext) {
    let new_file_manager = CreatorFileManager {
        id: object::new(ctx),
        creator,
        files: vec_set::empty(),
    };
    transfer::share_object(new_file_manager);
}

// 새로운 파일 생성
public fun create_file_nft(
    owner: address,
    walrus_blob_id: String,
    file_name: String,
    description: String,
    file_size: u64,
    file_type: u8,
    release_at: u64,
    clock: &Clock,
    manager: &mut CreatorFileManager,
    ctx: &mut TxContext,
): FileNFT {
    let new_file_nft = FileNFT {
        id: object::new(ctx),
        owner,
        walrus_blob_id,
        file_name,
        description,
        file_size,
        file_type,
        release_at,
        created_at: clock::timestamp_ms(clock),
        is_deleted: false,
    };

    vec_set::insert(&mut manager.files, object::id(&new_file_nft));

    event::emit(FileNFTCreated {
        file_nft_id: object::id(&new_file_nft),
        owner,
        walrus_blob_id,
        file_name,
        release_at,
    });
    new_file_nft
}

// 파일 생성 후 크리에이터에게 전송
public fun transfer_to_creator(file_nft: FileNFT, owner: address) {
    transfer::public_transfer(file_nft, owner);
}

// 파일 수정
public fun update_file_nft(
    file_nft: &mut FileNFT,
    new_walrus_blob_id: vector<u8>,
    new_file_name: vector<u8>,
    new_file_size: u64,
    new_file_type: u8,
    ctx: &mut TxContext,
) {
    let sender = tx_context::sender(ctx);

    assert!(sender == file_nft.owner, E_NOT_CREATOR);
    assert!(!file_nft.is_deleted, E_ALREADY_DELETED);

    if (vector::length(&new_walrus_blob_id) > 0) {
        file_nft.walrus_blob_id = utf8(new_walrus_blob_id);
    };
    if (vector::length(&new_file_name) > 0) {
        file_nft.file_name = utf8(new_file_name);
    };
    if (new_file_size != 0) {
        file_nft.file_size = new_file_size;
    };
    file_nft.file_type = new_file_type;
}

// 파일 삭제
public fun delete_file_nft(
    file_nft: &mut FileNFT,
    manager: &mut CreatorFileManager,
    ctx: &mut TxContext,
) {
    let sender = tx_context::sender(ctx);

    assert!(sender == file_nft.owner, E_NOT_CREATOR);
    assert!(!file_nft.is_deleted, E_ALREADY_DELETED);
    file_nft.is_deleted = true;

    vec_set::remove(&mut manager.files, &object::id(file_nft))
}

// 파일 공개 여부 확인
public fun is_released(file_nft: &FileNFT, clock: &Clock): bool {
    clock::timestamp_ms(clock) >= file_nft.release_at
}

// 파일 정보 조회
public fun get_file_info(file_nft: &FileNFT): (address, String, String, String, u64, u8, u64, u64) {
    (
        file_nft.owner,
        file_nft.file_name,
        file_nft.walrus_blob_id,
        file_nft.description,
        file_nft.file_size,
        file_nft.file_type,
        file_nft.release_at,
        file_nft.created_at,
    )
}
