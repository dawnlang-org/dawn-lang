cuda_tile.module @m {
  entry @n20_bf16_pers_tail_sm86(%arg0: tile<ptr<bf16>>, %arg1: tile<ptr<bf16>>, %arg2: tile<ptr<f32>>) {
    %0 = make_token : token
    %1 = constant <i32: 0> : tile<i32>
    %2 = assume div_by<16>, %arg2 : tile<ptr<f32>>
    %3 = offset %2, %1 : tile<ptr<f32>>, tile<i32> -> tile<ptr<f32>>
    %4 = make_tensor_view %3, shape = [371, 197], strides = [197, 1] : tensor_view<371x197xf32, strides=[197, 1]>
    %5 = make_partition_view %4 : partition_view<tile=(64x64), tensor_view<371x197xf32, strides=[197, 1]>, dim_map=[0, 1]>
    %6, %7, %8 = get_tile_block_id : tile<i32>
    %9 = constant <i32: 24> : tile<i32>
    %10, %11, %12 = get_num_tile_blocks : tile<i32>
    %13 = for %14 in (%6 to %9, step %10) : tile<i32> iter_values(%15 = %0) -> (token) {
      %16 = constant <i32: 16> : tile<i32>
      %17 = divi %14, %16 signed : tile<i32>
      %18 = constant <i32: 4> : tile<i32>
      %19 = muli %17, %18 : tile<i32>
      %20 = remi %14, %16 signed : tile<i32>
      %21 = constant <i32: 6> : tile<i32>
      %22 = subi %21, %19 : tile<i32>
      %23 = constant <i32: 4> : tile<i32>
      %24 = mini %22, %23 signed : tile<i32>
      %25 = remi %20, %24 signed : tile<i32>
      %26 = addi %19, %25 : tile<i32>
      %27 = divi %20, %24 signed : tile<i32>
      %28 = constant <f32: 0.0> : tile<64x64xf32>
      %29 = constant <i32: 0> : tile<i32>
      %30 = constant <i32: 4> : tile<i32>
      %31 = constant <i32: 1> : tile<i32>
      %32 = for %33 in (%29 to %30, step %31) : tile<i32> iter_values(%34 = %28) -> (tile<64x64xf32>) {
        %35 = assume div_by<16>, %arg0 : tile<ptr<bf16>>
        %36 = make_tensor_view %35, shape = [371, 101], strides = [101, 1] : tensor_view<371x101xbf16, strides=[101, 1]>
        %37 = make_partition_view %36 : partition_view<tile=(64x32), padding_value = zero, tensor_view<371x101xbf16, strides=[101, 1]>, dim_map=[0, 1]>
        %38, %39 = load_view_tko weak %37[%26, %33] token=%0 : partition_view<tile=(64x32), padding_value = zero, tensor_view<371x101xbf16, strides=[101, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<64x32xbf16>, token
        %40 = assume div_by<16>, %arg1 : tile<ptr<bf16>>
        %41 = make_tensor_view %40, shape = [101, 197], strides = [197, 1] : tensor_view<101x197xbf16, strides=[197, 1]>
        %42 = make_partition_view %41 : partition_view<tile=(32x64), padding_value = zero, tensor_view<101x197xbf16, strides=[197, 1]>, dim_map=[0, 1]>
        %43, %44 = load_view_tko weak %42[%33, %27] token=%0 : partition_view<tile=(32x64), padding_value = zero, tensor_view<101x197xbf16, strides=[197, 1]>, dim_map=[0, 1]>, tile<i32> -> tile<32x64xbf16>, token
        %45 = mmaf %38, %43, %34 : tile<64x32xbf16>, tile<32x64xbf16>, tile<64x64xf32>
        continue %45 : tile<64x64xf32>
      }
      %46 = store_view_tko weak %32, %5[%26, %27] token=%15 : tile<64x64xf32>, partition_view<tile=(64x64), tensor_view<371x197xf32, strides=[197, 1]>, dim_map=[0, 1]>, tile<i32> -> token
      continue %46 : token
    }
    return
  }
}
